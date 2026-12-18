import SwiftUI
import ServiceManagement

@main
struct frpBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var monitor = FrpMonitor.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView(monitor: monitor)
        } label: {
            StatusIconLabel(state: monitor.state)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindow: NSWindow?
    private var previewTask: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        FrpMonitor.shared.start()
        showPreviewWindowIfRequested()
    }

    func applicationWillTerminate(_ notification: Notification) {
        FrpMonitor.shared.handleAppQuit()
    }

    /// Development aid: `FRPBAR_PREVIEW=1` also shows the panel as a normal window.
    private func showPreviewWindowIfRequested() {
        guard ProcessInfo.processInfo.environment["FRPBAR_PREVIEW"] != nil else { return }
        Task { @MainActor in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 372, height: 520),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "frpBar 预览"
            let hosting = NSHostingView(rootView: PanelView(monitor: FrpMonitor.shared))
            // The window follows the panel's ideal height (pages differ in length).
            hosting.sizingOptions = [.intrinsicContentSize]
            window.contentView = hosting
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            previewWindow = window
            window.setContentSize(hosting.fittingSize)
            // Pages have different ideal heights; keep the window pinned to its top edge.
            previewTask = Task { @MainActor in
                var previous = hosting.fittingSize
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    let fitting = hosting.fittingSize
                    guard abs(fitting.height - previous.height) > 0.5 || abs(fitting.width - previous.width) > 0.5 else { continue }
                    let delta = fitting.height - previous.height
                    var origin = window.frame.origin
                    origin.y -= delta
                    window.setContentSize(fitting)
                    window.setFrameOrigin(origin)
                    previous = fitting
                }
            }
        }
    }
}

enum StatusColor {
    static func of(_ state: OverallState) -> Color {
        switch state {
        case .runningOK:
            return .green
        case .runningWithError:
            return .orange
        case .runningNoAdmin, .starting:
            return .blue
        case .serverUnreachable, .adminAuthFailed, .configError:
            return .red
        case .stopped, .unknown:
            return .gray
        }
    }
}

/// Menu-bar label. The SF Symbol follows the menu bar appearance by itself;
/// only the status dot is colored, punched out with a transparent ring so it
/// stays legible against both light and dark menu bars.
struct StatusIconLabel: View {
    let state: OverallState

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: "network")
                .font(.system(size: 15, weight: .medium))
            Circle()
                .fill(Color.black)
                .frame(width: 9, height: 9)
                .offset(x: 1.5, y: 1)
                .blendMode(.destinationOut)
        }
        .compositingGroup()
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(StatusColor.of(state))
                .frame(width: 6.5, height: 6.5)
                .offset(x: 0.25, y: -0.25)
        }
        .frame(width: 22, height: 18)
    }
}
