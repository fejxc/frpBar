import Foundation
import Combine

enum ConfigEditorError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

/// Draft state of the visual config editor. `buildText()` replays the drafts
/// onto the original file through `TomlDocumentEditor`, so untouched lines are
/// carried over verbatim.
@MainActor
final class ConfigEditorModel: ObservableObject {
    static let proxyTypes = ["tcp", "udp", "http", "https", "stcp", "xtcp", "sudp", "tcpmux"]
    static let visitorTypes = ["stcp", "xtcp", "sudp"]
    static let authMethods = ["token", "oidc"]

    static let modeledProxyKeys = ["name", "type", "localIP", "localPort", "remotePort", "customDomains", "subdomain", "secretKey", "plugin"]
    static let modeledVisitorKeys = ["name", "type", "serverName", "secretKey", "bindAddr", "bindPort"]
    static let modeledRootKeys = ["serverAddr", "serverPort", "user", "auth.method", "auth.token", "loginFailExit", "includes"]

    struct ProxyDraft: Identifiable, Equatable {
        var id = UUID()
        /// `TomlDocumentEditor` block id; nil for drafts that do not exist in the file yet.
        var blockID: String?
        var name = ""
        var type = "tcp"
        var localIP = ""
        var localPort = ""
        var remotePort = ""
        var customDomains = ""
        var subdomain = ""
        var secretKey = ""
        var plugin = ""
        var extraFields: [String] = []

        var isNew: Bool { blockID == nil }
    }

    struct VisitorDraft: Identifiable, Equatable {
        var id = UUID()
        var blockID: String?
        var name = ""
        var type = "stcp"
        var serverName = ""
        var secretKey = ""
        var bindAddr = ""
        var bindPort = ""
        var extraFields: [String] = []

        var isNew: Bool { blockID == nil }
    }

    struct FieldIssue: Identifiable, Equatable {
        let id: String
        let message: String
    }

    @Published var serverAddr = ""
    @Published var serverPort = ""
    @Published var user = ""
    @Published var authMethod = "token"
    @Published var authToken = ""
    @Published var loginFailExit = true
    @Published var proxies: [ProxyDraft] = []
    @Published var visitors: [VisitorDraft] = []
    @Published var loadError: String?
    @Published var saveError: String?
    @Published var isSaving = false

    private(set) var path = ""
    private(set) var fileName = ""
    private(set) var originalText = ""
    private(set) var extraRootFields: [String] = []
    private var original: FrpConfig?
    private var proxyOriginal: [String: ProxyConfig] = [:]
    private var visitorOriginal: [String: VisitorConfig] = [:]

    var isLoaded: Bool { original != nil }

    var isDirty: Bool {
        guard isLoaded else { return false }
        return (try? buildText()) != originalText
    }

    // MARK: - Loading

    func load(path: String) {
        self.path = path
        fileName = (path as NSString).lastPathComponent
        loadError = nil
        saveError = nil
        proxies = []
        visitors = []
        extraRootFields = []
        original = nil

        guard !path.isEmpty else {
            loadError = "尚未选择配置文件"
            return
        }
        let config: FrpConfig
        do {
            config = try FrpConfig.load(path: path)
        } catch {
            loadError = error.localizedDescription
            return
        }

        original = config
        originalText = config.rawText
        serverAddr = config.serverAddr ?? ""
        serverPort = config.serverPort.map(String.init) ?? ""
        user = config.user ?? ""
        authMethod = config.authMethod ?? "token"
        authToken = config.authToken ?? ""
        loginFailExit = config.loginFailExit ?? true

        let editor = TomlDocumentEditor(text: config.rawText)
        extraRootFields = Self.extraKeys(in: editor.root, modeled: Self.modeledRootKeys)

        proxyOriginal = [:]
        proxies = zip(editor.blocks(path: ["proxies"]), config.proxies).map { block, proxy in
            proxyOriginal[block.id] = proxy
            return ProxyDraft(
                blockID: block.id,
                name: proxy.name,
                type: proxy.type,
                localIP: proxy.localIP ?? "",
                localPort: proxy.localPort.map(String.init) ?? "",
                remotePort: proxy.remotePort.map(String.init) ?? "",
                customDomains: proxy.customDomains.joined(separator: ", "),
                subdomain: proxy.subdomain ?? "",
                secretKey: proxy.secretKey ?? "",
                plugin: proxy.plugin ?? "",
                extraFields: Self.extraKeys(in: block, modeled: Self.modeledProxyKeys)
            )
        }

        visitorOriginal = [:]
        visitors = zip(editor.blocks(path: ["visitors"]), config.visitors).map { block, visitor in
            visitorOriginal[block.id] = visitor
            return VisitorDraft(
                blockID: block.id,
                name: visitor.name,
                type: visitor.type,
                serverName: visitor.serverName ?? "",
                secretKey: visitor.secretKey ?? "",
                bindAddr: visitor.bindAddr ?? "",
                bindPort: visitor.bindPort.map(String.init) ?? "",
                extraFields: Self.extraKeys(in: block, modeled: Self.modeledVisitorKeys)
            )
        }
    }

    private static func extraKeys(in block: TomlDocumentEditor.Block, modeled: [String]) -> [String] {
        block.keyOrder.filter { !modeled.contains($0) }
    }

    // MARK: - Drafts

    func addProxy() {
        var draft = ProxyDraft()
        draft.localIP = "127.0.0.1"
        proxies.append(draft)
    }

    func addVisitor() {
        var draft = VisitorDraft()
        draft.bindAddr = "127.0.0.1"
        visitors.append(draft)
    }

    // MARK: - Validation

    func validate() -> [FieldIssue] {
        var issues: [FieldIssue] = []
        if serverAddr.trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append(FieldIssue(id: "serverAddr", message: "serverAddr 不能为空"))
        }
        issues.append(contentsOf: Self.portIssues(serverPort, id: "serverPort", label: "serverPort"))

        var names: Set<String> = []
        for proxy in proxies {
            let prefix = "proxy.\(proxy.id.uuidString)"
            let name = proxy.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty {
                issues.append(FieldIssue(id: "\(prefix).name", message: "name 不能为空"))
            } else if !names.insert(name).inserted {
                issues.append(FieldIssue(id: "\(prefix).name", message: "代理名重复：\(name)"))
            }
            issues.append(contentsOf: Self.portIssues(proxy.localPort, id: "\(prefix).localPort", label: "localPort"))
            issues.append(contentsOf: Self.portIssues(proxy.remotePort, id: "\(prefix).remotePort", label: "remotePort"))
        }
        var visitorNames: Set<String> = []
        for visitor in visitors {
            let prefix = "visitor.\(visitor.id.uuidString)"
            let name = visitor.name.trimmingCharacters(in: .whitespaces)
            if name.isEmpty {
                issues.append(FieldIssue(id: "\(prefix).name", message: "name 不能为空"))
            } else if !visitorNames.insert(name).inserted {
                issues.append(FieldIssue(id: "\(prefix).name", message: "visitor 名重复：\(name)"))
            }
            if visitor.serverName.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append(FieldIssue(id: "\(prefix).serverName", message: "serverName 不能为空"))
            }
            issues.append(contentsOf: Self.portIssues(visitor.bindPort, id: "\(prefix).bindPort", label: "bindPort"))
        }
        return issues
    }

    private static func portIssues(_ text: String, id: String, label: String) -> [FieldIssue] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        guard let value = Int(trimmed), (1...65535).contains(value) else {
            return [FieldIssue(id: id, message: "\(label) 需为 1–65535 的整数")]
        }
        return []
    }

    // MARK: - Building

    /// The edited document as text; throws when a field cannot be serialized.
    func buildText() throws -> String {
        guard let original else { return originalText }
        var editor = TomlDocumentEditor(text: originalText)

        try Self.setString(&editor, nil, "serverAddr", serverAddr, original: original.serverAddr, path: ["serverAddr"])
        try Self.setInt(&editor, nil, "serverPort", serverPort, original: original.serverPort, path: ["serverPort"])
        try Self.setString(&editor, nil, "user", user, original: original.user, path: ["user"])
        try Self.setString(&editor, nil, "auth.token", authToken, original: original.authToken, path: ["auth", "token"])
        if authMethod != (original.authMethod ?? "token") {
            editor.setKey(path: ["auth", "method"], value: TomlFormat.string(authMethod))
        }
        if loginFailExit != (original.loginFailExit ?? true) {
            editor.setKey(path: ["loginFailExit"], value: loginFailExit ? "true" : "false")
        }

        let keptProxies = Set(proxies.compactMap(\.blockID))
        for block in editor.blocks(path: ["proxies"]) where !keptProxies.contains(block.id) {
            editor.removeBlock(id: block.id)
        }
        for draft in proxies {
            if let blockID = draft.blockID, let block = editor.block(id: blockID), let proxy = proxyOriginal[blockID] {
                try Self.apply(draft, to: &editor, block: block.id, original: proxy)
            } else {
                editor.appendTable(path: ["proxies"], arrayElement: true, entries: try Self.entries(for: draft))
            }
        }

        let keptVisitors = Set(visitors.compactMap(\.blockID))
        for block in editor.blocks(path: ["visitors"]) where !keptVisitors.contains(block.id) {
            editor.removeBlock(id: block.id)
        }
        for draft in visitors {
            if let blockID = draft.blockID, let block = editor.block(id: blockID), let visitor = visitorOriginal[blockID] {
                try Self.apply(draft, to: &editor, block: block.id, original: visitor)
            } else {
                editor.appendTable(path: ["visitors"], arrayElement: true, entries: try Self.entries(for: draft))
            }
        }
        return editor.text
    }

    private static func apply(_ draft: ProxyDraft, to editor: inout TomlDocumentEditor, block: String, original: ProxyConfig) throws {
        try setString(&editor, block, "name", draft.name, original: original.name)
        try setString(&editor, block, "type", draft.type, original: original.type)
        try setString(&editor, block, "localIP", draft.localIP, original: original.localIP)
        try setInt(&editor, block, "localPort", draft.localPort, original: original.localPort)
        try setInt(&editor, block, "remotePort", draft.remotePort, original: original.remotePort)

        let domains = TomlFormat.parseList(draft.customDomains)
        if domains != original.customDomains {
            if domains.isEmpty {
                editor.remove(blockID: block, key: "customDomains")
            } else {
                editor.set(blockID: block, key: "customDomains", value: TomlFormat.stringArray(domains))
            }
        }
        try setString(&editor, block, "subdomain", draft.subdomain, original: original.subdomain)
        try setString(&editor, block, "secretKey", draft.secretKey, original: original.secretKey)
        try setString(&editor, block, "plugin", draft.plugin, original: original.plugin)
    }

    private static func apply(_ draft: VisitorDraft, to editor: inout TomlDocumentEditor, block: String, original: VisitorConfig) throws {
        try setString(&editor, block, "name", draft.name, original: original.name)
        try setString(&editor, block, "type", draft.type, original: original.type)
        try setString(&editor, block, "serverName", draft.serverName, original: original.serverName)
        try setString(&editor, block, "secretKey", draft.secretKey, original: original.secretKey)
        try setString(&editor, block, "bindAddr", draft.bindAddr, original: original.bindAddr)
        try setInt(&editor, block, "bindPort", draft.bindPort, original: original.bindPort)
    }

    /// Key/value list for a new `[[proxies]]` / `[[visitors]]` block (empty fields are omitted).
    private static func entries(for draft: ProxyDraft) throws -> [(key: String, value: String)] {
        var entries: [(String, String)] = [("name", TomlFormat.string(draft.name)), ("type", TomlFormat.string(draft.type))]
        if !draft.localIP.isEmpty { entries.append(("localIP", TomlFormat.string(draft.localIP))) }
        if !draft.localPort.isEmpty { entries.append(("localPort", try port(draft.localPort, "localPort"))) }
        if !draft.remotePort.isEmpty { entries.append(("remotePort", try port(draft.remotePort, "remotePort"))) }
        let domains = TomlFormat.parseList(draft.customDomains)
        if !domains.isEmpty { entries.append(("customDomains", TomlFormat.stringArray(domains))) }
        if !draft.subdomain.isEmpty { entries.append(("subdomain", TomlFormat.string(draft.subdomain))) }
        if !draft.secretKey.isEmpty { entries.append(("secretKey", TomlFormat.string(draft.secretKey))) }
        if !draft.plugin.isEmpty { entries.append(("plugin", TomlFormat.string(draft.plugin))) }
        return entries
    }

    private static func entries(for draft: VisitorDraft) throws -> [(key: String, value: String)] {
        var entries: [(String, String)] = [("name", TomlFormat.string(draft.name)), ("type", TomlFormat.string(draft.type))]
        if !draft.serverName.isEmpty { entries.append(("serverName", TomlFormat.string(draft.serverName))) }
        if !draft.secretKey.isEmpty { entries.append(("secretKey", TomlFormat.string(draft.secretKey))) }
        if !draft.bindAddr.isEmpty { entries.append(("bindAddr", TomlFormat.string(draft.bindAddr))) }
        if !draft.bindPort.isEmpty { entries.append(("bindPort", try port(draft.bindPort, "bindPort"))) }
        return entries
    }

    private static func port(_ text: String, _ label: String) throws -> String {
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), (1...65535).contains(value) else {
            throw ConfigEditorError.invalid("\(label) 需为 1–65535 的整数")
        }
        return String(value)
    }

    /// `block == nil` targets a dotted key at the document root.
    private static func setString(_ editor: inout TomlDocumentEditor, _ block: String?, _ key: String, _ text: String, original: String?, path: [String]? = nil) throws {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value == (original ?? "") { return }
        if value.isEmpty {
            if original != nil {
                if let block {
                    editor.remove(blockID: block, key: key)
                } else {
                    editor.removeKey(path: path ?? [key])
                }
            }
            return
        }
        if let block {
            editor.set(blockID: block, key: key, value: TomlFormat.string(value))
        } else {
            editor.setKey(path: path ?? [key], value: TomlFormat.string(value))
        }
    }

    private static func setInt(_ editor: inout TomlDocumentEditor, _ block: String?, _ key: String, _ text: String, original: Int?, path: [String]? = nil) throws {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value.isEmpty {
            if original != nil {
                if let block {
                    editor.remove(blockID: block, key: key)
                } else {
                    editor.removeKey(path: path ?? [key])
                }
            }
            return
        }
        guard let number = Int(value), (1...65535).contains(number) else {
            throw ConfigEditorError.invalid("\(key) 需为 1–65535 的整数")
        }
        if number == original { return }
        if let block {
            editor.set(blockID: block, key: key, value: String(number))
        } else {
            editor.setKey(path: path ?? [key], value: String(number))
        }
    }

    // MARK: - Saving

    /// Backs up the file, verifies the new text with `frpc verify`, then writes atomically.
    /// Returns an error message, or nil on success (backup file name in `backupName`).
    func save() async -> String? {
        isSaving = true
        defer { isSaving = false }

        let newText: String
        do {
            newText = try buildText()
        } catch {
            return error.localizedDescription
        }
        if let first = validate().first {
            return first.message
        }

        let directory = (path as NSString).deletingLastPathComponent
        let tempPath = (directory as NSString).appendingPathComponent(".frpbar-verify-\(UUID().uuidString).toml")
        do {
            try newText.write(toFile: tempPath, atomically: true, encoding: .utf8)
        } catch {
            return "无法写入临时文件：\(error.localizedDescription)"
        }
        defer { try? FileManager.default.removeItem(atPath: tempPath) }

        let binary = original?.frpcBinaryPath ?? FrpConfig.findFrpcBinary(configDir: directory)
        let verification = await Task.detached(priority: .userInitiated) {
            FrpProcessManager.capture(binary, ["verify", "-c", tempPath])
        }.value
        guard verification.status == 0 else {
            return "frpc 校验未通过：\(verification.output)"
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backup = path + ".bak-" + formatter.string(from: Date())
        do {
            try FileManager.default.copyItem(atPath: path, toPath: backup)
            try newText.write(toFile: path, atomically: true, encoding: .utf8)
        } catch {
            return "写入失败：\(error.localizedDescription)"
        }
        return nil
    }
}
