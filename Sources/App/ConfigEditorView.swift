import SwiftUI

struct ConfigEditorView: View {
    @ObservedObject var monitor: FrpMonitor
    let onBack: () -> Void

    @StateObject private var model = ConfigEditorModel()
    @State private var stage: Stage = .form
    @State private var hunks: [DiffHunk] = []
    @State private var pendingDelete: UUID?
    @State private var revealSecrets = false
    @State private var expanded: Set<UUID> = []
    @State private var showDiscardConfirm = false

    enum Stage {
        case form, diff, saved
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            switch stage {
            case .form:
                form
            case .diff:
                DiffPreviewView(
                    hunks: hunks,
                    error: model.saveError,
                    isSaving: model.isSaving,
                    onConfirm: { Task { await write() } },
                    onBack: { stage = .form }
                )
            case .saved:
                savedView
            }
        }
        .frame(width: 372)
        .onAppear { model.load(path: monitor.configPath) }
        .onChange(of: monitor.configPath) { model.load(path: $0) }
        .confirmationDialog("放弃未保存的修改？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { onBack() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("当前编辑内容尚未写入配置文件，返回后将被丢弃。")
        }
    }

    // MARK: - Header

    private var headerTitle: String {
        switch stage {
        case .form: return "编辑配置"
        case .diff: return "预览改动"
        case .saved: return "已保存"
        }
    }

    private func handleBack() {
        switch stage {
        case .diff:
            stage = .form
        case .form where model.isDirty:
            showDiscardConfirm = true
        default:
            onBack()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { handleBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain)
                .help(stage == .diff ? "返回修改" : "返回")
                .keyboardShortcut(.cancelAction)
            VStack(alignment: .leading, spacing: 1) {
                Text(headerTitle).font(.headline)
                Text(model.fileName).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
            if stage == .form, model.isDirty {
                Button("放弃") { model.load(path: model.path) }
                    .controlSize(.small)
                Button("保存…") { prepareDiff() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.isLoaded)
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - Form

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let error = model.saveError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { model.saveError = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange.opacity(0.12)))
                }
                serverSection
                proxiesSection
                visitorsSection
                Text("只有改动过的行会被重写；注释、顺序和这里没显示的字段原样保留。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
        .frame(height: 470)
    }

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("服务器")
                Spacer()
                Toggle("显示密钥", isOn: $revealSecrets)
                    .toggleStyle(.checkbox)
                    .font(.caption2)
            }
            if let error = model.loadError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else {
                FieldRow(label: "serverAddr", text: $model.serverAddr, issue: issue("serverAddr"), placeholder: "hz.example.com")
                FieldRow(label: "serverPort", text: $model.serverPort, issue: issue("serverPort"), placeholder: "7000")
                FieldRow(label: "user", text: $model.user, issue: nil, placeholder: "可选")
                PickerRow(label: "auth.method", selection: $model.authMethod, options: ConfigEditorModel.authMethods)
                SecretFieldRow(label: "auth.token", text: $model.authToken, reveal: revealSecrets, issue: nil)
                Toggle("登录失败时退出", isOn: $model.loginFailExit)
                    .controlSize(.small)
                    .help("对应配置项 loginFailExit")
                if !model.extraRootFields.isEmpty {
                    ExtraFieldsView(fields: model.extraRootFields)
                }
            }
        }
    }

    private var proxiesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("代理 · \(model.proxies.count)")
                Spacer()
                Button { addProxy() } label: { Image(systemName: "plus") }
                    .help("添加代理")
                    .buttonStyle(.borderless)
                    .disabled(!model.isLoaded)
            }
            ForEach($model.proxies) { $draft in
                ProxyCard(
                    draft: $draft,
                    issues: issues(prefixedBy: "proxy.\(draft.id.uuidString)"),
                    isExpanded: expansion(draft.id),
                    isDeleting: pendingDelete == draft.id,
                    revealSecrets: revealSecrets,
                    onDelete: { pendingDelete = draft.id },
                    onConfirmDelete: {
                        model.proxies.removeAll { $0.id == draft.id }
                        pendingDelete = nil
                    },
                    onCancelDelete: { pendingDelete = nil }
                )
            }
        }
    }

    private var visitorsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("visitor · \(model.visitors.count)")
                Spacer()
                Button { addVisitor() } label: { Image(systemName: "plus") }
                    .help("添加 visitor")
                    .buttonStyle(.borderless)
                    .disabled(!model.isLoaded)
            }
            ForEach($model.visitors) { $draft in
                VisitorCard(
                    draft: $draft,
                    issues: issues(prefixedBy: "visitor.\(draft.id.uuidString)"),
                    isExpanded: expansion(draft.id),
                    isDeleting: pendingDelete == draft.id,
                    revealSecrets: revealSecrets,
                    onDelete: { pendingDelete = draft.id },
                    onConfirmDelete: {
                        model.visitors.removeAll { $0.id == draft.id }
                        pendingDelete = nil
                    },
                    onCancelDelete: { pendingDelete = nil }
                )
            }
        }
    }

    private func issue(_ id: String) -> String? {
        model.validate().first { $0.id == id }?.message
    }

    private func issues(prefixedBy prefix: String) -> [ConfigEditorModel.FieldIssue] {
        model.validate().filter { $0.id.hasPrefix(prefix) }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } }
        )
    }

    private func addProxy() {
        model.addProxy()
        if let last = model.proxies.last { expanded.insert(last.id) }
    }

    private func addVisitor() {
        model.addVisitor()
        if let last = model.visitors.last { expanded.insert(last.id) }
    }

    // MARK: - Saving

    private func prepareDiff() {
        model.saveError = nil
        let issues = model.validate()
        guard issues.isEmpty else {
            for issue in issues {
                for draft in model.proxies where issue.id.hasPrefix("proxy.\(draft.id.uuidString)") {
                    expanded.insert(draft.id)
                }
                for draft in model.visitors where issue.id.hasPrefix("visitor.\(draft.id.uuidString)") {
                    expanded.insert(draft.id)
                }
            }
            model.saveError = "还有 \(issues.count) 处需要修正：" + issues.map(\.message).joined(separator: "；")
            return
        }
        let newText: String
        do {
            newText = try model.buildText()
        } catch {
            model.saveError = error.localizedDescription
            return
        }
        hunks = LineDiff.hunks(old: originalLines, new: Self.lines(of: newText))
        stage = .diff
    }

    private var originalLines: [String] {
        Self.lines(of: model.originalText)
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private func write() async {
        let error = await model.save()
        if let error {
            model.saveError = error
            return
        }
        model.load(path: model.path)
        monitor.loadConfig(path: model.path)
        await monitor.refresh()
        stage = .saved
    }

    private var savedView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                Text("已写入 \(model.fileName)").font(.headline)
            }
            Text("原文件已备份为 \(model.fileName).bak-<时间戳>。")
                .font(.caption)
                .foregroundStyle(.secondary)
            if monitor.running != nil {
                Text("frpc 正在运行，重启后新配置才会生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("稍后") { onBack() }
                    Spacer()
                    Button("重启 frpc") {
                        Task {
                            await monitor.restartFrpc()
                            onBack()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                Text("frpc 当前未运行，下次启动时生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("完成") { onBack() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Reusable rows

private struct SectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct FieldRow: View {
    let label: String
    @Binding var text: String
    let issue: String?
    var placeholder = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 96, alignment: .leading)
                    .padding(.top, 3)
                TextField(placeholder, text: $text)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
            }
            if let issue {
                Text(issue)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.leading, 104)
            }
        }
    }
}

struct SecretFieldRow: View {
    let label: String
    @Binding var text: String
    let reveal: Bool
    let issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                Text(label)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 96, alignment: .leading)
                    .padding(.top, 3)
                Group {
                    if reveal {
                        TextField("", text: $text)
                    } else {
                        SecureField("", text: $text)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.system(.caption, design: .monospaced))
            }
            if let issue {
                Text(issue)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.leading, 104)
            }
        }
    }
}

struct PickerRow: View {
    let label: String
    @Binding var selection: String
    let options: [String]

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 170)
        }
    }
}

struct ExtraFieldsView: View {
    let fields: [String]

    var body: some View {
        Text("其他字段（原样保留）：\(fields.joined(separator: ", "))")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Cards

struct ProxyCard: View {
    @Binding var draft: ConfigEditorModel.ProxyDraft
    let issues: [ConfigEditorModel.FieldIssue]
    let isExpanded: Binding<Bool>
    let isDeleting: Bool
    let revealSecrets: Bool
    let onDelete: () -> Void
    let onConfirmDelete: () -> Void
    let onCancelDelete: () -> Void

    @State private var showMore = false

    private func issue(_ key: String) -> String? {
        issues.first { $0.id.hasSuffix(".\(key)") }?.message
    }

    private var proxyType: String {
        draft.type.lowercased()
    }

    private var showsRemotePort: Bool {
        ["tcp", "udp"].contains(proxyType) || !draft.remotePort.isEmpty || issue("remotePort") != nil
    }

    private var showsDomainFields: Bool {
        ["http", "https", "tcpmux"].contains(proxyType)
            || !draft.customDomains.isEmpty
            || !draft.subdomain.isEmpty
            || issue("customDomains") != nil
            || issue("subdomain") != nil
    }

    private var showsSecretKey: Bool {
        ["stcp", "xtcp", "sudp"].contains(proxyType) || !draft.secretKey.isEmpty
    }

    private var hasExtraFieldsToToggle: Bool {
        !showsRemotePort || !showsDomainFields || !showsSecretKey || draft.plugin.isEmpty
    }

    var body: some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                FieldRow(label: "name", text: $draft.name, issue: issue("name"), placeholder: "必填")
                PickerRow(label: "type", selection: $draft.type, options: ConfigEditorModel.proxyTypes)
                FieldRow(label: "localIP", text: $draft.localIP, issue: nil, placeholder: "127.0.0.1")
                FieldRow(label: "localPort", text: $draft.localPort, issue: issue("localPort"))
                if showsRemotePort {
                    FieldRow(label: "remotePort", text: $draft.remotePort, issue: issue("remotePort"))
                }
                if showsDomainFields {
                    FieldRow(label: "customDomains", text: $draft.customDomains, issue: nil, placeholder: "逗号分隔")
                    FieldRow(label: "subdomain", text: $draft.subdomain, issue: nil)
                }
                if showsSecretKey {
                    SecretFieldRow(label: "secretKey", text: $draft.secretKey, reveal: revealSecrets, issue: nil)
                }
                if !draft.plugin.isEmpty {
                    FieldRow(label: "plugin", text: $draft.plugin, issue: nil, placeholder: "可选")
                }
                if hasExtraFieldsToToggle {
                    DisclosureGroup("更多字段", isExpanded: $showMore) {
                        VStack(alignment: .leading, spacing: 8) {
                            if !showsRemotePort {
                                FieldRow(label: "remotePort", text: $draft.remotePort, issue: issue("remotePort"))
                            }
                            if !showsDomainFields {
                                FieldRow(label: "customDomains", text: $draft.customDomains, issue: nil, placeholder: "逗号分隔")
                                FieldRow(label: "subdomain", text: $draft.subdomain, issue: nil)
                            }
                            if !showsSecretKey {
                                SecretFieldRow(label: "secretKey", text: $draft.secretKey, reveal: revealSecrets, issue: nil)
                            }
                            if draft.plugin.isEmpty {
                                FieldRow(label: "plugin", text: $draft.plugin, issue: nil, placeholder: "可选")
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if !draft.extraFields.isEmpty {
                    ExtraFieldsView(fields: draft.extraFields)
                }
                deleteRow(name: draft.name)
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                if draft.isNew {
                    BadgeView(text: "新")
                }
                Text(draft.name.isEmpty ? "（未命名）" : draft.name)
                    .font(.system(.caption, design: .monospaced))
                    .bold()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(draft.type).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(remoteSummary)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !issues.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.caption)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
    }

    private var remoteSummary: String {
        let type = draft.type.lowercased()
        if ["stcp", "xtcp", "sudp"].contains(type) { return "仅 visitor 可访问" }
        if ["http", "https"].contains(type) {
            return draft.customDomains.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        }
        return draft.remotePort.isEmpty ? "" : ":\(draft.remotePort)"
    }

    private func deleteRow(name: String) -> some View {
        HStack {
            if isDeleting {
                Text("删除代理「\(name.isEmpty ? "未命名" : name)」？")
                    .font(.caption)
                    .foregroundStyle(.red)
                Spacer()
                Button("取消", action: onCancelDelete).controlSize(.small)
                Button("删除", role: .destructive, action: onConfirmDelete).controlSize(.small)
            } else {
                Spacer()
                Button("删除此代理", role: .destructive, action: onDelete).controlSize(.small)
            }
        }
    }
}

struct VisitorCard: View {
    @Binding var draft: ConfigEditorModel.VisitorDraft
    let issues: [ConfigEditorModel.FieldIssue]
    let isExpanded: Binding<Bool>
    let isDeleting: Bool
    let revealSecrets: Bool
    let onDelete: () -> Void
    let onConfirmDelete: () -> Void
    let onCancelDelete: () -> Void

    private func issue(_ key: String) -> String? {
        issues.first { $0.id.hasSuffix(".\(key)") }?.message
    }

    var body: some View {
        DisclosureGroup(isExpanded: isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                FieldRow(label: "name", text: $draft.name, issue: issue("name"), placeholder: "必填")
                PickerRow(label: "type", selection: $draft.type, options: ConfigEditorModel.visitorTypes)
                FieldRow(label: "serverName", text: $draft.serverName, issue: issue("serverName"), placeholder: "服务端代理名")
                SecretFieldRow(label: "secretKey", text: $draft.secretKey, reveal: revealSecrets, issue: nil)
                FieldRow(label: "bindAddr", text: $draft.bindAddr, issue: nil, placeholder: "127.0.0.1")
                FieldRow(label: "bindPort", text: $draft.bindPort, issue: issue("bindPort"))
                if !draft.extraFields.isEmpty {
                    ExtraFieldsView(fields: draft.extraFields)
                }
                HStack {
                    if isDeleting {
                        Text("删除 visitor「\(draft.name.isEmpty ? "未命名" : draft.name)」？")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer()
                        Button("取消", action: onCancelDelete).controlSize(.small)
                        Button("删除", role: .destructive, action: onConfirmDelete).controlSize(.small)
                    } else {
                        Spacer()
                        Button("删除此 visitor", role: .destructive, action: onDelete).controlSize(.small)
                    }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                if draft.isNew {
                    BadgeView(text: "新")
                }
                Text(draft.name.isEmpty ? "（未命名）" : draft.name)
                    .font(.system(.caption, design: .monospaced))
                    .bold()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("\(draft.type) visitor").font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(draft.bindPort.isEmpty ? "" : "127.0.0.1:\(draft.bindPort)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if !issues.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).font(.caption)
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.purple.opacity(0.06)))
    }
}

// MARK: - Diff preview

struct DiffPreviewView: View {
    let hunks: [DiffHunk]
    let error: String?
    let isSaving: Bool
    let onConfirm: () -> Void
    let onBack: () -> Void

    private var removed: Int { hunks.flatMap(\.lines).filter { $0.kind == .removed }.count }
    private var added: Int { hunks.flatMap(\.lines).filter { $0.kind == .added }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("将写入 \(added) 行新增、\(removed) 行删除；其余内容保持不变。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(hunks.enumerated()), id: \.offset) { _, hunk in
                        HunkView(hunk: hunk)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .frame(height: 360)
            .background(Color(NSColor.textBackgroundColor))
            Divider()
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }
            HStack {
                Button("返回修改", action: onBack)
                Spacer()
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Button("写入文件", action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving)
            }
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

struct HunkView: View {
    let hunk: DiffHunk

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.vertical, 2)
            ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                DiffLineView(line: line)
            }
        }
    }
}

struct DiffLineView: View {
    let line: DiffLine

    private var prefix: String {
        switch line.kind {
        case .context: return " "
        case .added: return "+"
        case .removed: return "-"
        }
    }

    private var tint: Color {
        switch line.kind {
        case .context: return .clear
        case .added: return .green
        case .removed: return .red
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(line.oldNumber.map(String.init) ?? "")
                .frame(width: 26, alignment: .trailing)
            Text(line.newNumber.map(String.init) ?? "")
                .frame(width: 26, alignment: .trailing)
                .foregroundStyle(tint == .clear ? Color.secondary : tint)
            Text(prefix + line.text)
                .foregroundStyle(line.kind == .removed ? Color.primary.opacity(0.92) : Color.primary)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 1)
        .padding(.horizontal, 6)
        .background(tint == .clear ? Color.clear : tint.opacity(line.kind == .removed ? 0.16 : 0.13))
    }
}
