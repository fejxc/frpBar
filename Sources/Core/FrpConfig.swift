import Foundation

enum FrpConfigError: LocalizedError {
    case notFound(String)
    case unreadable(String)
    case legacyAdminFields
    case malformedAdminFields
    case binaryMissing(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let path): return "找不到配置文件：\(path)"
        case .unreadable(let path): return "无法读取配置文件：\(path)"
        case .legacyAdminFields:
            return "配置文件使用了旧版 adminAddr/adminPort 字段，请改用 webServer.* 写法后再开启。"
        case .malformedAdminFields:
            return "配置文件已有 webServer.* 字段但未设置 webServer.port，请手动修正后再开启。"
        case .binaryMissing(let path): return "找不到 frpc 可执行文件：\(path)"
        }
    }
}

/// frpc's local admin API (`webServer.*` in frpc.toml).
struct AdminAPIConfig: Equatable {
    var addr: String
    var port: Int
    var user: String?
    var password: String?

    var baseURL: URL {
        let host = addr.contains(":") && !addr.hasPrefix("[") ? "[\(addr)]" : addr
        return URL(string: "http://\(host):\(port)") ?? URL(string: "http://127.0.0.1:\(port)")!
    }
}

struct ProxyConfig: Identifiable, Equatable {
    var id: String { name }

    var name: String
    var type: String
    var localIP: String?
    var localPort: Int?
    var remotePort: Int?
    var customDomains: [String] = []
    var subdomain: String?
    var plugin: String?
    var secretKey: String?
    var hasSecretKey = false

    var localAddr: String {
        guard let port = localPort else { return localIP ?? "" }
        return "\(localIP ?? "127.0.0.1"):\(port)"
    }

    var isSecretType: Bool { ["stcp", "xtcp", "sudp"].contains(type.lowercased()) }
}

struct VisitorConfig: Identifiable, Equatable {
    var id: String { name }

    var name: String
    var type: String
    var serverName: String?
    var secretKey: String?
    var bindAddr: String?
    var bindPort: Int?

    var localAddr: String {
        guard let port = bindPort else { return bindAddr ?? "" }
        return "\(bindAddr ?? "127.0.0.1"):\(port)"
    }
}

/// A parsed frpc TOML configuration file plus the helpers needed to manage it.
struct FrpConfig {
    var path: String
    var rawText: String
    var serverAddr: String?
    var serverPort: Int?
    var user: String?
    var authMethod: String?
    var authToken: String?
    var loginFailExit: Bool?
    var adminAPI: AdminAPIConfig?
    var hasLegacyAdminFields: Bool
    var proxies: [ProxyConfig]
    var visitors: [VisitorConfig]
    var parserWarnings: [String]

    var directory: String { (path as NSString).deletingLastPathComponent }
    var fileName: String { (path as NSString).lastPathComponent }

    var serverText: String {
        guard let addr = serverAddr else { return "未设置 serverAddr" }
        return serverPort.map { "\(addr):\($0)" } ?? addr
    }

    var frpcBinaryPath: String { FrpConfig.findFrpcBinary(configDir: directory) }

    // MARK: - Loading

    static func load(path: String) throws -> FrpConfig {
        let manager = FileManager.default
        guard manager.fileExists(atPath: path) else { throw FrpConfigError.notFound(path) }

        let text: String
        if let utf8 = try? String(contentsOfFile: path, encoding: .utf8) {
            text = utf8
        } else if let latin = try? String(contentsOfFile: path, encoding: .isoLatin1) {
            text = latin
        } else {
            throw FrpConfigError.unreadable(path)
        }

        let parser = TomlParser(text: text)
        let doc = try parser.parse()

        var proxies: [ProxyConfig] = []
        for table in doc.tables("proxies") {
            guard let name = table["name"]?.stringValue else { continue }
            proxies.append(
                ProxyConfig(
                    name: name,
                    type: table["type"]?.stringValue ?? "tcp",
                    localIP: table["localIP"]?.stringValue,
                    localPort: table["localPort"]?.intValue,
                    remotePort: table["remotePort"]?.intValue,
                    customDomains: table["customDomains"]?.stringArrayValue ?? [],
                    subdomain: table["subdomain"]?.stringValue,
                    plugin: table["plugin"]?.stringValue,
                    secretKey: table["secretKey"]?.stringValue,
                    hasSecretKey: table["secretKey"]?.stringValue?.isEmpty == false
                )
            )
        }

        var visitors: [VisitorConfig] = []
        for table in doc.tables("visitors") {
            guard let name = table["name"]?.stringValue else { continue }
            visitors.append(
                VisitorConfig(
                    name: name,
                    type: table["type"]?.stringValue ?? "stcp",
                    serverName: table["serverName"]?.stringValue,
                    secretKey: table["secretKey"]?.stringValue,
                    bindAddr: table["bindAddr"]?.stringValue,
                    bindPort: table["bindPort"]?.intValue
                )
            )
        }

        let hasLegacyAdminFields = ["adminAddr", "adminPort", "adminUser", "adminPwd"].contains { doc.get($0) != nil }
        var adminAPI: AdminAPIConfig?
        if let port = doc.int("webServer.port"), port > 0 {
            adminAPI = AdminAPIConfig(
                addr: doc.string("webServer.addr") ?? "127.0.0.1",
                port: port,
                user: doc.string("webServer.user"),
                password: doc.string("webServer.password")
            )
        } else if hasLegacyAdminFields, let port = doc.int("adminPort"), port > 0 {
            adminAPI = AdminAPIConfig(
                addr: doc.string("adminAddr") ?? "127.0.0.1",
                port: port,
                user: doc.string("adminUser"),
                password: doc.string("adminPwd")
            )
        }

        return FrpConfig(
            path: path,
            rawText: text,
            serverAddr: doc.string("serverAddr"),
            serverPort: doc.int("serverPort"),
            user: doc.string("user"),
            authMethod: doc.string("auth.method"),
            authToken: doc.string("auth.token"),
            loginFailExit: doc.bool("loginFailExit"),
            adminAPI: adminAPI,
            hasLegacyAdminFields: hasLegacyAdminFields,
            proxies: proxies,
            visitors: visitors,
            parserWarnings: parser.warnings
        )
    }

    // MARK: - Discovery

    /// Candidate config files, most specific first. `FRPBAR_CONFIG` wins so the
    /// app (and the self-test) can be pointed at a specific file.
    static func defaultConfigPath() -> String? {
        let manager = FileManager.default
        if let override = ProcessInfo.processInfo.environment["FRPBAR_CONFIG"], !override.isEmpty {
            return override
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let items = try? manager.contentsOfDirectory(atPath: home) {
            for item in items.sorted() where item.hasPrefix("frp") {
                let folder = (home as NSString).appendingPathComponent(item)
                var isDirectory: ObjCBool = false
                if manager.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue {
                    candidates.append((folder as NSString).appendingPathComponent("frpc.toml"))
                }
            }
        }
        candidates.append((home as NSString).appendingPathComponent(".config/frp/frpc.toml"))
        candidates.append("/opt/homebrew/etc/frp/frpc.toml")
        candidates.append("/usr/local/etc/frp/frpc.toml")
        candidates.append("/etc/frp/frpc.toml")

        let existing = candidates.filter { manager.fileExists(atPath: $0) }
        guard !existing.isEmpty else { return nil }

        func modificationDate(_ path: String) -> Date {
            (try? manager.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        }
        return existing.max { modificationDate($0) < modificationDate($1) }
    }

    /// All frpc TOML files in a directory (frps configs and backups excluded).
    static func configFiles(in directory: String) -> [String] {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(atPath: directory) else { return [] }
        return items
            .filter { $0.hasSuffix(".toml") && !$0.hasPrefix("frps") && !$0.hasPrefix(".") }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { (directory as NSString).appendingPathComponent($0) }
    }

    static func findFrpcBinary(configDir: String) -> String {
        let manager = FileManager.default
        let candidates = [
            (configDir as NSString).appendingPathComponent("frpc"),
            "/opt/homebrew/bin/frpc",
            "/usr/local/bin/frpc",
            "/usr/bin/frpc",
            "/opt/local/bin/frpc",
        ]
        return candidates.first { manager.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    // MARK: - Admin API

    /// Inserts a `webServer.*` block before the first table header so that it
    /// stays at the top level of the TOML document.
    static func insertAdminAPIBlock(into text: String, addr: String, port: Int, user: String, password: String) -> String {
        let block = [
            "webServer.addr = \"\(addr)\"",
            "webServer.port = \(port)",
            "webServer.user = \"\(user)\"",
            "webServer.password = \"\(password)\"",
        ]

        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let headerIndex = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count

        var insertion: [String] = []
        if headerIndex > 0, !lines[headerIndex - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertion.append("")
        }
        insertion.append(contentsOf: block)
        if headerIndex < lines.count { insertion.append("") }

        lines.insert(contentsOf: insertion, at: headerIndex)
        return lines.joined(separator: "\n")
    }

    /// Backs up the config, writes the admin API block and returns the backup path.
    @discardableResult
    static func writeAdminAPI(configPath: String, addr: String, port: Int, user: String, password: String) throws -> String {
        guard FileManager.default.fileExists(atPath: configPath) else { throw FrpConfigError.notFound(configPath) }

        let original: String
        if let utf8 = try? String(contentsOfFile: configPath, encoding: .utf8) {
            original = utf8
        } else {
            original = try String(contentsOfFile: configPath, encoding: .isoLatin1)
        }
        let alreadyHasServerFields = original
            .components(separatedBy: .newlines)
            .contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix("webServer.") }
        if alreadyHasServerFields { throw FrpConfigError.malformedAdminFields }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backupPath = configPath + ".bak-" + formatter.string(from: Date())
        try FileManager.default.copyItem(atPath: configPath, toPath: backupPath)

        let updated = insertAdminAPIBlock(into: original, addr: addr, port: port, user: user, password: password)
        do {
            try updated.write(toFile: configPath, atomically: true, encoding: .utf8)
        } catch {
            throw FrpConfigError.unreadable(configPath)
        }
        return backupPath
    }

    /// Picks a free loopback port, starting at `startingAt`.
    static func firstFreePort(startingAt port: Int) -> Int {
        var candidate = port
        while candidate < port + 50 {
            if isPortFree(candidate) { return candidate }
            candidate += 1
        }
        return port
    }

    static func isPortFree(_ port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    static func randomPassword(length: Int = 24) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] })
    }
}
