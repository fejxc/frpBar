import Foundation

enum FrpProcessError: LocalizedError {
    case binaryMissing(String)
    case alreadyRunning(Int32)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryMissing(let path): return "找不到 frpc 可执行文件：\(path)"
        case .alreadyRunning(let pid): return "frpc 已在运行（PID \(pid)）"
        case .launchFailed(let reason): return "启动 frpc 失败：\(reason)"
        }
    }
}

struct RunningFrpc: Equatable {
    let pid: Int32
    let command: String
}

/// Starts frpc as a child process (logs go to ~/Library/Logs/frpBar/) and
/// detects frpc instances started elsewhere, e.g. from a Terminal.
@MainActor
final class FrpProcessManager: ObservableObject {
    @Published private(set) var managedPID: Int32?

    private var process: Process?
    private var logHandle: FileHandle?

    nonisolated static var logDirectory: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return library.appendingPathComponent("Logs/frpBar", isDirectory: true)
    }

    nonisolated static func logFileURL(for config: FrpConfig) -> URL {
        logDirectory.appendingPathComponent(config.fileName + ".log")
    }

    var isManagedRunning: Bool {
        guard let process else { return false }
        return process.isRunning
    }

    // MARK: - Managed lifecycle

    @discardableResult
    func start(config: FrpConfig) throws -> Int32 {
        if let process, process.isRunning { return process.processIdentifier }

        let binary = config.frpcBinaryPath
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            throw FrpProcessError.binaryMissing(binary)
        }

        let logURL = Self.logFileURL(for: config)
        do {
            try FileManager.default.createDirectory(at: Self.logDirectory, withIntermediateDirectories: true)
            try Self.rotateLogIfNeeded(at: logURL)
            if !FileManager.default.fileExists(atPath: logURL.path) {
                FileManager.default.createFile(atPath: logURL.path, contents: nil)
            }
        } catch {
            throw FrpProcessError.launchFailed("无法创建日志目录：\(error.localizedDescription)")
        }

        // O_APPEND keeps writes at the end even if the log is truncated from the 日志 page.
        let descriptor = open(logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard descriptor >= 0 else {
            throw FrpProcessError.launchFailed("无法打开日志文件：\(String(cString: strerror(errno)))")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: binary)
        child.arguments = ["-c", config.path]
        child.currentDirectoryURL = URL(fileURLWithPath: config.directory)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        child.environment = environment
        child.standardOutput = handle
        child.standardError = handle
        child.standardInput = FileHandle.nullDevice
        child.terminationHandler = { [weak self] terminated in
            let pid = terminated.processIdentifier
            let status = terminated.terminationStatus
            DispatchQueue.main.async { [weak self] in self?.processDidTerminate(pid: pid, status: status) }
        }

        do {
            try child.run()
        } catch {
            throw FrpProcessError.launchFailed(error.localizedDescription)
        }

        process = child
        logHandle = handle
        managedPID = child.processIdentifier
        Self.append("===== frpBar 启动 frpc（\(Self.timestamp())）=====", to: handle)
        return child.processIdentifier
    }

    func stopManaged() async {
        guard let process, process.isRunning else {
            cleanup()
            return
        }
        let pid = process.processIdentifier
        process.terminate()
        await Self.waitForExit(pid: pid, timeout: 4)
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        cleanup()
    }

    /// Used on app termination: send SIGTERM and return immediately.
    func terminateManagedForQuit() {
        process?.terminate()
    }

    func stopExternal(pid: Int32) async {
        guard kill(pid, 0) == 0 else { return }
        kill(pid, SIGTERM)
        await Self.waitForExit(pid: pid, timeout: 4)
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    private func cleanup() {
        process = nil
        managedPID = nil
        try? logHandle?.close()
        logHandle = nil
    }

    private func processDidTerminate(pid: Int32, status: Int32) {
        guard process?.processIdentifier == pid else { return }
        Self.append("===== frpc 已退出（status \(status)，\(Self.timestamp())）=====", to: logHandle)
        cleanup()
    }

    private static func waitForExit(pid: Int32, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if kill(pid, 0) != 0 { return }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    /// Keeps one previous copy (`.1`) when the log grows past 20 MB.
    private static func rotateLogIfNeeded(at url: URL) throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes?[.size] as? UInt64, size > 20 * 1024 * 1024 else { return }
        let previous = url.appendingPathExtension("1")
        if FileManager.default.fileExists(atPath: previous.path) {
            try FileManager.default.removeItem(at: previous)
        }
        try FileManager.default.moveItem(at: url, to: previous)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    private static func append(_ line: String, to handle: FileHandle?) {
        guard let handle else { return }
        try? handle.write(contentsOf: Data((line + "\n").utf8))
    }

    // MARK: - Detection of externally started frpc

    /// Fast-path verification for a previously detected PID so steady-state
    /// polling avoids scanning every process on the system via `proc_listallpids`.
    nonisolated static func isStillRunning(_ candidate: RunningFrpc, config: FrpConfig) -> Bool {
        let pid = candidate.pid
        guard pid > 0, kill(pid, 0) == 0,
              let path = executablePath(pid: pid) else { return false }
        let name = (path as NSString).lastPathComponent
        let binaryName = (config.frpcBinaryPath as NSString).lastPathComponent
        guard name == "frpc" || name == binaryName || path == config.frpcBinaryPath else { return false }
        guard let arguments = processArguments(pid: pid),
              let cwd = currentDirectory(pid: pid) else { return false }
        return argumentsLoadConfig(arguments, cwd: cwd, config: config)
    }

    /// Finds the frpc process that was started with `config`, without spawning
    /// helper processes: libproc gives us the executable path and cwd, and
    /// `KERN_PROCARGS2` gives the argument list.
    nonisolated static func detectSync(config: FrpConfig) -> RunningFrpc? {
        for pid in frpcPIDs(config: config) {
            guard let arguments = processArguments(pid: pid),
                  let cwd = currentDirectory(pid: pid),
                  argumentsLoadConfig(arguments, cwd: cwd, config: config) else { continue }
            return RunningFrpc(pid: pid, command: ([executablePath(pid: pid) ?? "frpc"] + arguments.dropFirst()).joined(separator: " "))
        }
        return nil
    }

    /// `frpc -c frpc.toml` (relative to the process cwd), `./frpc -c /abs/frpc.toml`
    /// and `frpc --config=frpc.toml` all resolve to the same absolute path.
    nonisolated static func argumentsLoadConfig(_ arguments: [String], cwd: String, config: FrpConfig) -> Bool {
        var configArgument: String?
        for (index, token) in arguments.enumerated() {
            if token == "-c" || token == "--config" {
                if index + 1 < arguments.count { configArgument = arguments[index + 1] }
                break
            }
            if token.hasPrefix("--config=") {
                configArgument = String(token.dropFirst("--config=".count))
                break
            }
        }
        guard let configArgument else { return false }
        let resolved = configArgument.hasPrefix("/")
            ? configArgument
            : (cwd as NSString).appendingPathComponent(configArgument)
        return (resolved as NSString).standardizingPath == (config.path as NSString).standardizingPath
    }

    nonisolated static func frpcPIDs(config: FrpConfig) -> [pid_t] {
        let needed = proc_listallpids(nil, 0)
        guard needed > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(needed) + 128)
        let written = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard written > 0 else { return [] }
        let binaryName = (config.frpcBinaryPath as NSString).lastPathComponent
        return pids.prefix(Int(written)).filter { pid in
            guard pid > 0, let path = executablePath(pid: pid) else { return false }
            let name = (path as NSString).lastPathComponent
            return name == "frpc" || name == binaryName || path == config.frpcBinaryPath
        }
    }

    nonisolated static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    nonisolated static func currentDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    nonisolated static func processArguments(pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }

        var arguments: [String] = []
        while index < size, arguments.count < Int(argc) {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments.isEmpty ? nil : arguments
    }

    /// Runs a helper binary synchronously and returns its exit status plus combined output.
    nonisolated static func capture(_ launchPath: String, _ arguments: [String]) -> (status: Int32, output: String) {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else {
            return (127, "找不到可执行文件：\(launchPath)")
        }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: launchPath)
        child.arguments = arguments
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        child.standardInput = FileHandle.nullDevice
        guard (try? child.run()) != nil else { return (126, "无法启动 \(launchPath)") }
        child.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (child.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
