import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @ObservedObject var monitor: FrpMonitor
    let onBack: () -> Void
    let onEdit: () -> Void

    @State private var loginEnabled = false
    @State private var loginNote: String?
    @State private var showEnableAdminConfirm = false
    @State private var needsSystemSettings = false

    private static let loginIntentKey = "loginItemEnabled"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { onBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .help("返回")
                    .keyboardShortcut(.cancelAction)
                Text("设置").font(.headline)
                Spacer()
                Text("frpBar \(appVersion)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    configSection
                    adminSection
                    appSection
                    logSection
                }
                .padding(14)
            }
            .frame(maxHeight: 470)
        }
        .onAppear { refreshLoginState() }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    private var configSelection: Binding<String> {
        Binding(
            get: { monitor.configPath },
            set: { monitor.selectConfig(path: $0) }
        )
    }

    private var configSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("配置文件")
            if !monitor.configFiles.isEmpty {
                Picker("配置文件", selection: configSelection) {
                    ForEach(monitor.configFiles, id: \.self) { path in
                        Text((path as NSString).lastPathComponent).tag(path)
                    }
                }
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(monitor.configPath.isEmpty ? "未选择" : monitor.configPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    if monitor.config != nil {
                        Button("编辑配置文件…") { onEdit() }
                            .help("可视化编辑 serverAddr / 代理 / visitor，保存前先校验并预览改动")
                    }
                    Button("选择…") { pickConfig() }
                    Spacer()
                    Button { reveal(monitor.configPath) } label: { Image(systemName: "folder") }
                        .help("在 Finder 中显示")
                        .disabled(monitor.configPath.isEmpty)
                }
                .controlSize(.small)
            }
            if let config = monitor.config {
                LabeledContent("服务器") {
                    Text(config.serverText).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("frpc 程序") {
                    Text(config.frpcBinaryPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("代理 / visitor") {
                    Text("\(config.proxies.count) / \(config.visitors.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = monitor.configError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var adminSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("管理接口")
            if let admin = monitor.config?.adminAPI {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("已开启：\(admin.baseURL.absoluteString)").font(.caption)
                }
                Text("来自配置文件的 webServer.*；仅本机可访问，密码只保存在 frpc.toml 中。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if monitor.config != nil {
                Text("未开启。开启后可以看到每个代理的运行状态与错误信息；将向配置文件写入 webServer 配置（自动备份、随机密码）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("一键开启管理接口") { showEnableAdminConfirm = true }
                    .confirmationDialog("开启管理接口？", isPresented: $showEnableAdminConfirm, titleVisibility: .visible) {
                        Button("写入并重启 frpc") { Task { await monitor.enableAdminAPIAndRestart() } }
                        Button("仅写入配置") { Task { monitor.notice = await monitor.enableAdminAPI() } }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将修改 \(monitor.config?.fileName ?? "frpc.toml")，原文件自动备份；新配置需重启 frpc 后生效。")
                    }
            }
        }
    }

    private var appSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("应用")
            Toggle("登录时自动启动 frpBar", isOn: Binding(get: { loginEnabled }, set: { setLogin($0) }))
            if let note = loginNote {
                HStack(alignment: .top, spacing: 8) {
                    Text(note).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    if needsSystemSettings {
                        Button("打开系统设置") { SMAppService.openSystemSettingsLoginItems() }
                            .controlSize(.small)
                    }
                }
            }
            Toggle("启动 frpBar 时自动启动 frpc", isOn: $monitor.autoStartFrpc)
            Text("frpBar 启动后若发现 frpc 未运行则自动启动；与上一项一起开启，登录后隧道会自动恢复。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("退出 frpBar 时同时停止 frpc", isOn: $monitor.stopFrpcOnQuit)
            Text("默认关闭：退出菜单栏图标后 frpc 继续运行，隧道不会中断。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("日志")
            HStack {
                Text(FrpProcessManager.logDirectory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("打开") { NSWorkspace.shared.open(FrpProcessManager.logDirectory) }
            }
            Text("只有由 frpBar 启动的 frpc 才会写日志到这里。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func pickConfig() {
        let panel = NSOpenPanel()
        panel.title = "选择 frpc 配置文件"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true
        if !monitor.configPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: monitor.configPath).deletingLastPathComponent()
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            monitor.selectConfig(path: url.path)
        }
    }

    private func reveal(_ path: String) {
        guard !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func refreshLoginState() {
        let status = SMAppService.mainApp.status
        loginEnabled = status == .enabled
        needsSystemSettings = false
        if status == .requiresApproval {
            loginNote = "需要在 系统设置 → 通用 → 登录项 中允许 frpBar。"
            needsSystemSettings = true
        } else if status != .enabled, UserDefaults.standard.bool(forKey: Self.loginIntentKey) {
            // The login item is tied to the app's code signature; an ad-hoc
            // signature changes on every rebuild, so the entry goes stale after reinstall.
            loginNote = "登录项已失效（重新安装后签名会变化），请重新打开此开关。"
        } else {
            loginNote = nil
        }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            UserDefaults.standard.set(enabled, forKey: Self.loginIntentKey)
            loginNote = nil
        } catch {
            loginNote = error.localizedDescription
        }
        refreshLoginState()
    }
}
