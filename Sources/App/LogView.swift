import SwiftUI

struct LogView: View {
    @ObservedObject var monitor: FrpMonitor
    let onBack: () -> Void

    @State private var lines: [String] = []
    @State private var filterText = ""
    @State private var autoScroll = true
    @State private var lastFileStamp: FileStamp?

    private struct FileStamp: Equatable {
        let path: String
        let size: UInt64
        let modified: Date?
    }

    private var logURL: URL? {
        guard let config = monitor.config else { return nil }
        return FrpProcessManager.logFileURL(for: config)
    }

    private var filteredLines: [String] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return lines }
        return lines.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { onBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .help("返回")
                    .keyboardShortcut(.cancelAction)
                Text("日志").font(.headline)
                Spacer()
                Button { autoScroll.toggle() } label: {
                    Image(systemName: autoScroll ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line.circle")
                        .foregroundStyle(autoScroll ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(autoScroll ? "自动滚到底部：已开启（点击暂停）" : "自动滚到底部：已暂停（点击开启）")
                Button("清空") { clear() }
                    .controlSize(.small)
                    .disabled(logURL == nil || lines.isEmpty)
                Button { if let url = logURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("在 Finder 中显示")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
            if monitor.config != nil && !lines.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("筛选日志…", text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("清除筛选")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(NSColor.controlBackgroundColor))
                Divider()
            }
            if monitor.config == nil {
                Text("未选择配置文件")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lines.isEmpty {
                Text("暂无日志。只有由 frpBar 启动的 frpc 才会写入 \(logURL?.lastPathComponent ?? "日志文件")。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
            } else if filteredLines.isEmpty {
                Text("没有匹配“\(filterText)”的日志")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(filteredLines.enumerated()), id: \.offset) { index, line in
                                Text(line)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(lineColor(for: line))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .onAppear {
                        if autoScroll, !filteredLines.isEmpty {
                            proxy.scrollTo(filteredLines.count - 1, anchor: .bottom)
                        }
                    }
                    .onChange(of: filteredLines.count) { count in
                        if autoScroll, count > 0 {
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                    .onChange(of: autoScroll) { enabled in
                        if enabled, !filteredLines.isEmpty {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(filteredLines.count - 1, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 372, height: 420)
        .background(Color(NSColor.textBackgroundColor))
        .task(id: logURL) {
            lastFileStamp = nil
            await loadIfChanged()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await loadIfChanged()
            }
        }
    }

    private func lineColor(for line: String) -> Color {
        if line.contains("[E]") || line.localizedCaseInsensitiveContains("error") || line.localizedCaseInsensitiveContains("failed") {
            return .red
        }
        if line.contains("[W]") || line.localizedCaseInsensitiveContains("warn") {
            return .orange
        }
        return .primary
    }

    private func loadIfChanged() async {
        guard let url = logURL else {
            if !lines.isEmpty { lines = [] }
            lastFileStamp = nil
            return
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = attrs?[.size] as? UInt64 ?? 0
        let modified = attrs?[.modificationDate] as? Date
        let stamp = FileStamp(path: url.path, size: size, modified: modified)
        guard stamp != lastFileStamp else { return }
        lastFileStamp = stamp

        let loaded = await Task.detached(priority: .utility) {
            Self.readTail(url: url, fileSize: size)
        }.value
        guard !Task.isCancelled, lines != loaded else { return }
        lines = loaded
    }

    nonisolated private static func readTail(url: URL, fileSize size: UInt64) -> [String] {
        guard size > 0, let handle = try? FileHandle(forReadingFrom: url) else {
            return []
        }
        defer { try? handle.close() }

        let tail: UInt64 = 200_000
        try? handle.seek(toOffset: size > tail ? size - tail : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self).strippingANSI
        if size > tail, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !FrpMonitor.isPollingNoise($0) }
            .suffix(500)
            .map { $0 }
    }

    private func clear() {
        guard let url = logURL else { return }
        try? "".write(to: url, atomically: true, encoding: .utf8)
        lines = []
        lastFileStamp = nil
    }
}
