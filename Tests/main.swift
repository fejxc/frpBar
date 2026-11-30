//
//  main.swift
//  frpBar self-test: exercises the Core layer without a GUI.
//
//  Usage: selftest [--config /path/to/frpc.toml]
//

import Foundation

var failures = 0

func check(_ condition: Bool, _ name: String) {
    if condition {
        print("  ✓ \(name)")
    } else {
        failures += 1
        print("  ✗ \(name)")
    }
}

// MARK: [1] TOML

print("[1] TOML 解析")
let sample = """
serverAddr = "hz.example.com"   # 行尾注释
serverPort = 7000
auth.method = "token"
auth.token = "secret#not-a-comment"
loginFailExit = false

[[proxies]]
name = "vnc-5901"
type = "tcp"
localIP = "127.0.0.1"
localPort = 5900
remotePort = 5901

[[proxies]]
name = "web"
type = "http"
localPort = 8080
customDomains = [
  "a.example.com",
  "b.example.com", # 多行数组里的注释
]
subdomain = 'x'

[[proxies]]
name = "stcp-ssh"
type = "stcp"
secretKey = "k"
allowedUsers = ["u1", "u2"]

[[visitors]]
name = "v"
type = "stcp"
serverName = "stcp-ssh"
bindAddr = "127.0.0.1"
bindPort = 5822
"""
let doc = try TomlDocument.parse(sample)
check(doc.string("serverAddr") == "hz.example.com", "字符串与行尾注释")
check(doc.int("serverPort") == 7000, "整数")
check(doc.string("auth.token") == "secret#not-a-comment", "字符串里的 # 不是注释")
check(doc.bool("loginFailExit") == false, "布尔")
check(doc.tables("proxies").count == 3, "[[proxies]] 数组表")
check(doc.tables("proxies")[1]["customDomains"]?.stringArrayValue == ["a.example.com", "b.example.com"], "多行数组")
check(doc.tables("proxies")[1]["subdomain"]?.stringValue == "x", "字面量字符串")
check(doc.tables("proxies")[2]["allowedUsers"]?.stringArrayValue == ["u1", "u2"], "单行数组")
check(doc.tables("visitors").first?["serverName"]?.stringValue == "stcp-ssh", "[[visitors]]")
check(doc.int("webServer.port") == nil, "缺失键返回 nil")

// MARK: [2] FrpConfig

print("[2] FrpConfig 加载与管理接口写入")
let tempDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("frpbar-selftest-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
let configPath = tempDirectory.appendingPathComponent("frpc.toml").path
try sample.write(toFile: configPath, atomically: true, encoding: .utf8)

let config = try FrpConfig.load(path: configPath)
check(config.adminAPI == nil, "未配置时 adminAPI 为空")
check(config.serverText == "hz.example.com:7000", "serverAddr:serverPort")
check(config.proxies.count == 3 && config.visitors.count == 1, "代理与 visitor 数量")
check(config.proxies[0].localAddr == "127.0.0.1:5900", "本地地址")
check(FrpConfig.configFiles(in: tempDirectory.path) == [configPath], "目录内配置文件列表")
check(FrpMonitor.remoteText(for: config.proxies[0], status: nil, config: config) == "hz.example.com:5901", "tcp 远程地址 = serverAddr:remotePort")
check(FrpMonitor.remoteText(for: config.proxies[2], status: nil, config: config) == "仅 visitor 可访问", "stcp 远程地址提示")
check(FrpMonitor.remoteText(for: config.proxies[1], status: nil, config: config) == "a.example.com", "http 自定义域名")

let backupPath = try FrpConfig.writeAdminAPI(configPath: configPath, addr: "127.0.0.1", port: 7400, user: "admin", password: "abc123")
check(FileManager.default.fileExists(atPath: backupPath), "已创建备份")
let updatedText = try String(contentsOfFile: configPath, encoding: .utf8)
let adminRange = updatedText.range(of: "webServer.port = 7400")
let proxiesRange = updatedText.range(of: "[[proxies]]")
check(adminRange != nil && proxiesRange != nil && adminRange!.lowerBound < proxiesRange!.lowerBound, "webServer 块插入在 [[proxies]] 之前")
let reloaded = try FrpConfig.load(path: configPath)
check(reloaded.adminAPI?.port == 7400 && reloaded.adminAPI?.password == "abc123", "重新加载后解析出管理接口")
check(reloaded.adminAPI?.baseURL.absoluteString == "http://127.0.0.1:7400", "baseURL")
check(reloaded.proxies.count == 3, "写入后代理仍可解析")

do {
    try FrpConfig.writeAdminAPI(configPath: configPath, addr: "127.0.0.1", port: 7401, user: "admin", password: "x")
    check(false, "重复写入应被拒绝")
} catch {
    check(true, "重复写入应被拒绝")
}
check(FrpConfig.randomPassword(length: 24).count == 24, "随机密码长度")
check(FrpConfig.isPortFree(1) == false || geteuid() == 0, "端口占用检测（1 端口通常被占用）")

// MARK: [3] Process detection

print("[3] 进程检测")
let fakeConfig = FrpConfig(
    path: "/tmp/frpc.toml", rawText: "", serverAddr: nil, serverPort: nil, user: nil, authMethod: nil, authToken: nil, loginFailExit: nil,
    adminAPI: nil, hasLegacyAdminFields: false, proxies: [], visitors: [], parserWarnings: []
)
check(FrpProcessManager.argumentsLoadConfig(["./frpc", "-c", "frpc.toml"], cwd: "/tmp", config: fakeConfig), "匹配 ./frpc -c frpc.toml（相对路径按进程 cwd 解析）")
check(FrpProcessManager.argumentsLoadConfig(["frpc", "--config=/tmp/frpc.toml"], cwd: "/", config: fakeConfig), "匹配 --config=")
check(!FrpProcessManager.argumentsLoadConfig(["./frpc", "-c", "frpc-visitor.toml"], cwd: "/tmp", config: fakeConfig), "不匹配其他配置")
check(!FrpProcessManager.argumentsLoadConfig(["./frpc", "-c", "frpc.toml"], cwd: "/Users/someone/elsewhere/frp", config: fakeConfig), "同名配置但目录不同 → 不匹配")
print("  说明: `frpc verify -c frpc.toml` 之类的一次性子命令也会被匹配（已知限制）")
print("  当前匹配 /tmp/frpc.toml 的 frpc 进程: \(FrpProcessManager.detectSync(config: fakeConfig).map { "PID \($0.pid) \($0.command)" } ?? "无")")
print("  日志目录: \(FrpProcessManager.logDirectory.path)")

// MARK: [4] TomlDocumentEditor

print("[4] TomlDocumentEditor（逐行保留编辑）")
let source = """
# frpc 配置
serverAddr = "hz.example.com"   # 服务器
serverPort = 7000
auth.method = "token"
auth.token = "secret"
loginFailExit = false

[[proxies]]
name = "vnc"
type = "tcp"
localIP = "127.0.0.1"
localPort = 5900
remotePort = 5901   # 对外端口
transport.useEncryption = true

[[proxies]]
name = "web"
type = "http"
localPort = 8080
customDomains = [
  "a.example.com",
  "b.example.com",
]

[[visitors]]
name = "v"
type = "stcp"
serverName = "ssh"
bindPort = 5822
"""
var editor = TomlDocumentEditor(text: source)
check(editor.text == source, "无修改时逐字节还原")
check(editor.root.keys["auth.token"] != nil, "根表点分键")
check(editor.blocks(path: ["proxies"]).count == 2 && editor.blocks(path: ["visitors"]).count == 1, "块识别")
editor.setKey(path: ["serverPort"], value: "7100")
check(editor.text.contains("serverPort = 7100\n"), "修改整数")
check(editor.text.contains("# 服务器") && editor.text.contains("# frpc 配置"), "注释保留")
editor.setKey(path: ["auth", "token"], value: "\"newsecret\"")
check(editor.text.contains("auth.token = \"newsecret\"\n"), "修改点分键 auth.token")
let web = editor.blocks(path: ["proxies"])[1]
editor.set(blockID: web.id, key: "customDomains", value: "[\"c.example.com\"]")
check(!editor.text.contains("a.example.com") && editor.text.contains("customDomains = [\"c.example.com\"]\n"), "多行数组折叠为单行")
check(editor.text.contains("type = \"http\"\nlocalPort = 8080\ncustomDomains = [\"c.example.com\"]\n\n[[visitors]]"), "折叠后块结构保持")
editor.set(blockID: web.id, key: "subdomain", value: "\"x\"")
check(editor.text.contains("customDomains = [\"c.example.com\"]\nsubdomain = \"x\"\n"), "缺失键插入到块末尾")
editor.setKey(path: ["user"], value: "\"me\"")
check(editor.text.contains("serverAddr = \"hz.example.com\"   # 服务器\n"), "原有行未被改动（含行尾注释）")
check(editor.text.contains("user = \"me\"\n\n[[proxies]]"), "根表新键插入到第一个表头之前")
editor.removeKey(path: ["loginFailExit"])
check(!editor.text.contains("loginFailExit"), "删除键")
editor.remove(blockID: editor.blocks(path: ["proxies"])[0].id, key: "transport.useEncryption")
check(!editor.text.contains("transport"), "删除块内其他键")
editor.appendTable(path: ["proxies"], arrayElement: true, entries: [("name", "\"new\""), ("type", "\"tcp\"")])
let appended = editor.blocks(path: ["proxies"])
check(appended.count == 3 && editor.text.contains("subdomain = \"x\"\n\n[[proxies]]\nname = \"new\"\ntype = \"tcp\"\n\n[[visitors]]"), "追加的 [[proxies]] 块紧跟最后一个同路径块")
editor.removeBlock(id: appended[0].id)
check(editor.blocks(path: ["proxies"]).count == 2 && !editor.text.contains("name = \"vnc\""), "删除 [[proxies]] 块")
let reparsed = try TomlDocument.parse(editor.text)
check(reparsed.tables("proxies").count == 2 && reparsed.int("serverPort") == 7100 && reparsed.string("user") == "me", "编辑结果仍是合法 TOML")
var crlf = TomlDocumentEditor(text: "a = 1\r\n")
crlf.setKey(path: ["a"], value: "2")
check(crlf.text == "a = 2\r\n", "CRLF 文件保持 CRLF")
check(TomlFormat.string("x\"y\\z\n") == "\"x\\\"y\\\\z\\n\"" && TomlFormat.parseList("a, \"b\", [c]") == ["a", "b", "c"], "TOML 转义与列表解析")

// MARK: [5] ConfigEditorModel

print("[5] ConfigEditorModel")
let editorConfigPath = tempDirectory.appendingPathComponent("frpc-editor.toml").path
try source.write(toFile: editorConfigPath, atomically: true, encoding: .utf8)
await MainActor.run {
    let model = ConfigEditorModel()
    model.load(path: editorConfigPath)
    check(model.isLoaded && model.proxies.count == 2 && model.visitors.count == 1, "加载草稿")
    check(!model.isDirty && model.validate().isEmpty, "初始状态：无改动、无错误")
    check(model.proxies[0].extraFields == ["transport.useEncryption"], "代理额外字段")
    model.serverPort = "7100"
    model.proxies[1].customDomains = "c.example.com"
    model.addProxy()
    model.proxies[2].name = "new"
    model.proxies[2].remotePort = "6000"
    guard let text = try? model.buildText() else {
        check(false, "buildText")
        return
    }
    check(model.isDirty, "有改动")
    check(text.contains("serverPort = 7100") && text.contains("customDomains = [\"c.example.com\"]") && text.contains("remotePort = 6000"), "模型回放到原文")
    check(text.contains("# 服务器") && text.contains("transport.useEncryption = true"), "未触及内容保留")
    check(model.validate().isEmpty, "校验通过")
    model.serverPort = "abc"
    check(model.validate().contains { $0.id == "serverPort" }, "端口校验")
    model.serverPort = "7100"
    model.proxies[2].name = "web"
    check(model.validate().contains { $0.id.hasSuffix(".name") }, "代理名重复校验")
    model.load(path: editorConfigPath)
    check(!model.isDirty, "放弃修改后恢复")
}
runLineDiffTests(check: check)

// MARK: [6] Optional real config

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--config"), index + 1 < arguments.count {
    let path = arguments[index + 1]
    print("[4] 真实配置 \(path)")
    do {
        let real = try FrpConfig.load(path: path)
        print("  server=\(real.serverText) proxies=\(real.proxies.map(\.name)) visitors=\(real.visitors.map(\.name)) admin=\(real.adminAPI?.baseURL.absoluteString ?? "未开启")")
        print("  frpc=\(real.frpcBinaryPath)")
        if let admin = real.adminAPI {
            let client = FrpAdminClient(config: admin)
            let health = await client.health()
            print("  healthz=\(health)")
            if health {
                let statuses = try await client.status()
                for status in statuses { print("  - \(status.name) [\(status.type)] \(status.status) \(status.err)") }
            }
        }
        if let running = FrpProcessManager.detectSync(config: real) {
            print("  进程: PID \(running.pid) \(running.command)")
        } else {
            print("  进程: 未检测到使用该配置的 frpc")
        }
        if arguments.contains("--start-stop"), real.adminAPI != nil {
            print("  启停测试（由 frpBar 托管启动 frpc）")
            let manager = FrpProcessManager()
            let pid = try manager.start(config: real)
            var healthy = false
            for _ in 0..<25 {
                try await Task.sleep(nanoseconds: 200_000_000)
                if await FrpAdminClient(config: real.adminAPI!).health() { healthy = true; break }
            }
            check(healthy, "frpc 启动后管理接口可达（PID \(pid)）")
            check(FrpProcessManager.detectSync(config: real)?.pid == pid, "检测到由 frpBar 启动的进程")
            if healthy {
                let statuses = try await FrpAdminClient(config: real.adminAPI!).status()
                for status in statuses { print("    - \(status.name) [\(status.type)] \(status.status) \(status.err)") }
            }
            await manager.stopManaged()
            check(FrpProcessManager.detectSync(config: real) == nil, "停止后进程消失")
            let logText = (try? String(contentsOfFile: FrpProcessManager.logFileURL(for: real).path, encoding: .utf8)) ?? ""
            check(logText.contains("frpBar 启动 frpc") && logText.contains("frpc 已退出"), "日志包含启动/退出标记")
        }
    } catch {
        print("  失败: \(error.localizedDescription)")
        failures += 1
    }
}

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)
