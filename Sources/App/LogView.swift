import SwiftUI

struct LogView: View {
    @ObservedObject var monitor: FrpMonitor
    let onBack: () -> Void

    @State private var lines: [String] = []

    private var logURL: URL? {
        guard let config = monitor.config else { return nil }
        return FrpProcessManager.logFileURL(for: config)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button { onBack() } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain)
                    .help("返回")
                Text("日志").font(.headline)
                Spacer()
                Button("清空") { clear() }
                    .disabled(logURL == nil || lines.isEmpty)
                Button { if let url = logURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } } label: {
                    Image(systemName: "folder")
                }
                .help("在 Finder 中显示")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            Divider()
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
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                Text(line)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
                    .onChange(of: lines.count) { _ in proxy.scrollTo(lines.count - 1, anchor: .bottom) }
                }
            }
        }
        .frame(width: 372, height: 420)
        .background(Color(NSColor.textBackgroundColor))
        .task {
            load()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                load()
            }
        }
    }

    private func load() {
        guard let url = logURL, let handle = try? FileHandle(forReadingFrom: url) else {
            lines = []
            return
        }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let tail = 200_000
        try? handle.seek(toOffset: size > tail ? size - UInt64(tail) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self).strippingANSI
        if size > tail, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
            .filter { !FrpMonitor.isPollingNoise($0) }
            .suffix(500)
            .map { $0 }
    }

    private func clear() {
        guard let url = logURL else { return }
        try? "".write(to: url, atomically: true, encoding: .utf8)
        lines = []
    }
}
