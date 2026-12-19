import AppKit
import SwiftUI

@main
struct HostbarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    /// Hostbar lives in the menu bar (no Dock icon). The window only opens by itself on the very first launch.
    private let firstLaunch = !UserDefaults.standard.bool(forKey: "launchedBefore")

    var body: some Scene {
        Window("Hostbar", id: "main") {
            ProjectsView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
                .onAppear { UserDefaults.standard.set(true, forKey: "launchedBefore") }
        }
        .defaultSize(width: 1040, height: 720)
        .defaultLaunchBehavior(firstLaunch ? .presented : .suppressed)

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            MenuBarLabel(running: model.runningCount > 0)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// The menu bar icon. It is always alive, so it also hands the "open window" action to the app delegate.
private struct MenuBarLabel: View {
    let running: Bool
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(running ? "MenuBarOn" : "MenuBarOff")
            .task {
                AppDelegate.openMainWindow = {
                    openWindow(id: "main")
                    NSApp.activate()
                }
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = Updater.shared
        // Unit tests run inside the app; don't start servers there.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        AppModel.shared.start()
    }

    /// Servers keep running in the menu bar when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Hostbar again (Finder, Spotlight) shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Self.openMainWindow?() }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
}

extension AppModel {
    var runningCount: Int { runtime.values.filter { $0.state == .running }.count }
}
