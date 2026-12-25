import SwiftUI

struct PanelView: View {
    @ObservedObject var monitor: FrpMonitor

    @State private var page: Page = .main
    @State private var showStopConfirm = false

    enum Page {
        case main, settings, logs, editor
    }

    var body: some View {
        VStack(spacing: 0) {
            switch page {
            case .main:
                mainPanel
            case .settings:
                SettingsView(monitor: monitor, onBack: { page = .main }, onEdit: { page = .editor })
            case .logs:
                LogView(monitor: monitor, onBack: { page = .main })
            case .editor:
                ConfigEditorView(monitor: monitor, onBack: { page = .settings })
            }
        }
        .frame(width: 372)
        .background(Color(NSColor.windowBackgroundColor))
        .animation(.easeOut(duration: 0.14), value: page)
        .onAppear { monitor.setPanelVisible(true) }
        .onDisappear { monitor.setPanelVisible(false) }
    }

    // MARK: - Main page

    private var mainPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            statusSection
            Divider()
            proxyList
            Divider()
            footer
        }
        .confirmationDialog("停止 frpc？", isPresented: $showStopConfirm, titleVisibility: .visible) {
            Button("停止 frpc", role: .destructive) { Task { await monitor.stopFrpc() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(verbatim: "frpc（PID \(monitor.running?.pid ?? 0)）不是由 frpBar 启动的，将直接向该进程发送终止信号。")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(StatusColor.of(monitor.state))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("frpc").font(.system(.headline, design: .rounded))
                    if monitor.isManaged {
                        BadgeView(text: "frpBar 托管")
                    }
                }
                Text(monitor.config?.serverText ?? "未选择配置文件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if monitor.configFiles.count > 1 {
                Picker("配置文件", selection: configSelection) {
                    ForEach(monitor.configFiles, id: \.self) { path in
                        Text((path as NSString).lastPathComponent).tag(path)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .help(monitor.configPath)
            } else if let config = monitor.config {
                Text(config.fileName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var configSelection: Binding<String> {
        Binding(
            get: { monitor.configPath },
            set: { monitor.selectConfig(path: $0) }
        )
    }

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(monitor.state.label)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(StatusColor.of(monitor.state))
                Spacer()
                if let pid = monitor.running?.pid {
                    Text(verbatim: "PID \(pid)\(monitor.isManaged ? "" : " · 外部启动")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let update = monitor.lastUpdate {
                    (Text("更新于 ") + Text(update, style: .time))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
            if let hint = statusHint {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let action = statusHintAction {
                        Button(action.title) { action.perform() }
                            .buttonStyle(.link)
                            .font(.caption.weight(.medium))
                            .controlSize(.small)
                    }
                }
            }
            if let adminError = monitor.adminError {
                Text(adminError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = monitor.notice {
                HStack(alignment: .top, spacing: 8) {
                    Text(notice)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { monitor.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("关闭")
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.1)))
            }
            if monitor.isManaged, let line = monitor.lastLogLine {
                Text(line)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusHint: String? {
        switch monitor.state {
        case .stopped:
            return monitor.config == nil ? "请在“设置”中选择 frpc 配置文件。" : "点击“启动”运行 frpc。"
        case .runningNoAdmin:
            return monitor.config?.adminAPI == nil
                ? "frpc 正在运行，但配置中未开启管理接口，无法查看各代理状态。可在“设置”中一键开启。"
                : "管理接口无响应：运行中的 frpc 可能是用旧配置启动的，点击“重启”后生效。"
        case .serverUnreachable:
            return "frpc 正在运行，但尚未登录到服务器。请检查 serverAddr / serverPort、auth.token 以及网络。"
        case .runningWithError:
            return "有代理未正常启动，错误信息见下方列表。"
        case .configError:
            return monitor.configError
        case .starting, .runningOK, .adminAuthFailed, .unknown:
            return nil
        }
    }

    private var statusHintAction: (title: String, perform: () -> Void)? {
        switch monitor.state {
        case .stopped where monitor.config == nil:
            return ("去选择配置文件 →", { page = .settings })
        case .runningNoAdmin where monitor.config?.adminAPI == nil:
            return ("去设置开启管理接口 →", { page = .settings })
        default:
            return nil
        }
    }

    private var proxyList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if monitor.proxies.isEmpty {
                    Text(monitor.config == nil ? "未选择配置文件" : "配置文件中没有定义代理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                ForEach(monitor.proxies) { proxy in
                    ProxyRow(proxy: proxy)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(maxHeight: 320)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            switch monitor.state {
            case .stopped, .configError:
                Button("启动") { Task { await monitor.startFrpc() } }
                    .disabled(monitor.config == nil || monitor.isBusy)
            case .starting:
                ProgressView()
                    .controlSize(.small)
                Text("启动中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            default:
                Button("停止") {
                    if monitor.isManaged {
                        Task { await monitor.stopFrpc() }
                    } else {
                        showStopConfirm = true
                    }
                }
                .disabled(monitor.isBusy)
                Button("重启") { Task { await monitor.restartFrpc() } }
                    .disabled(monitor.isBusy || monitor.config == nil)
            }
            Spacer()
            Button { page = .logs } label: { Image(systemName: "doc.text") }
                .help("日志")
                .buttonStyle(.borderless)
                .disabled(monitor.config == nil)
            Button { page = .settings } label: { Image(systemName: "gearshape") }
                .help("设置")
                .buttonStyle(.borderless)
            Divider()
                .frame(height: 14)
                .padding(.horizontal, 2)
            Button { NSApp.terminate(nil) } label: { Image(systemName: "rectangle.portrait.and.arrow.right") }
                .help("退出 frpBar")
                .buttonStyle(.borderless)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct BadgeView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
            .foregroundStyle(Color.accentColor)
    }
}

struct ProxyRow: View {
    let proxy: ProxyDisplay

    @State private var isHovering = false
    @State private var copied = false

    private var primaryCopyText: String {
        if !proxy.remoteAddr.isEmpty, !proxy.isVisitor {
            return proxy.remoteAddr
        }
        return proxy.localAddr
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(proxy.isVisitor ? Color.purple : Color.accentColor)
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(proxy.name)
                        .font(.system(.subheadline, design: .monospaced))
                        .bold()
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(proxy.type.uppercased())
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    StatusChip(chip: proxy.chip, text: proxy.status)
                }
                if !proxy.remoteAddr.isEmpty {
                    HStack(spacing: 6) {
                        Text("\(proxy.localAddr) → \(proxy.remoteAddr)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        if (isHovering || copied), !primaryCopyText.isEmpty {
                            Button {
                                copy(primaryCopyText)
                                copied = true
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                                    copied = false
                                }
                            } label: {
                                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .labelStyle(.iconOnly)
                                    .font(.caption2)
                                    .foregroundStyle(copied ? Color.green : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(copied ? "已复制" : (proxy.isVisitor ? "复制本地地址" : "复制远程地址"))
                        }
                    }
                }
                if let errorText = proxy.errorText {
                    Text(errorText)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(isHovering ? 0.07 : 0.045)))
        .onHover { isHovering = $0 }
        .contextMenu {
            if !proxy.remoteAddr.isEmpty, !proxy.isVisitor {
                Button("复制远程地址") { copy(proxy.remoteAddr) }
            }
            if !proxy.localAddr.isEmpty {
                Button("复制本地地址") { copy(proxy.localAddr) }
            }
        }
    }

    private var iconName: String {
        switch proxy.type.lowercased() {
        case "http", "https":
            return "globe"
        case "stcp", "xtcp", "sudp":
            return "lock.shield"
        default:
            return proxy.isVisitor ? "arrow.right.circle" : "arrow.left.arrow.right"
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

struct StatusChip: View {
    let chip: ProxyDisplay.Chip
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private var color: Color {
        switch chip {
        case .running: return .green
        case .error: return .red
        case .pending: return .orange
        case .unknown, .offline: return .gray
        case .info: return .purple
        }
    }
}
