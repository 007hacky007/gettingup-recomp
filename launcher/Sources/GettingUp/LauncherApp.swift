import SetupCore
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: LauncherModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { MainActor.assumeIsolated { model?.quit() } }
}

struct LauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = LauncherModel()

    var body: some Scene {
        Window("Getting Up", id: "launcher") {
            LauncherView(model: model)
                .frame(width: 760)
                .fixedSize()
                .preferredColorScheme(.dark)
                .tint(.spray)
                .onAppear {
                    delegate.model = model
                    Snapshot.takeIfAsked()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

extension Color {
    static let spray = Color(red: 1.0, green: 0.55, blue: 0.10)
    static let wall = Color(red: 0.10, green: 0.09, blue: 0.10)
}

/// GU_LAUNCHER_SNAPSHOT=file.png: the window's own picture, for the README and for checking it; then it quits.
@MainActor
enum Snapshot {
    static func takeIfAsked() {
        guard let path = ProcessInfo.processInfo.environment["GU_LAUNCHER_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let view = NSApp.windows.first(where: { $0.isVisible })?.contentView?.superview,
               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            NSApp.terminate(nil)
        }
    }
}
