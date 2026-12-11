import AppKit
import SwiftData
import SwiftUI

@main
struct VaultApp: App {
    @State private var env = AppEnvironment.live()
    /// Warns about unsaved editor documents on quit.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(MonitorSettings.menuBarKey) private var showsMenuBarIcon = true

    var body: some Scene {
        // One main window: openWindow(id: "main") from the shelf or palette brings it to
        // the front instead of opening another copy sharing the same sheets and alerts.
        Window("Vault", id: "main") {
            RootView()
                .environment(env)
                .environment(env.lock)
                .frame(minWidth: 800, minHeight: 460)
        }
        .modelContainer(env.modelContainer)
        .commands {
            VaultCommands(env: env, lock: env.lock)
            TextEditingCommands()
        }

        WindowGroup("Session", id: "session", for: SessionRequest.self) { $request in
            SessionWindow(request: request)
                .environment(env)
                .environment(env.lock)
        }
        .modelContainer(env.modelContainer)
        .defaultSize(width: 980, height: 620)

        Window("Monitoring", id: "monitoring") {
            MonitoringView()
                .environment(env)
                .environment(env.lock)
        }
        .defaultSize(width: 640, height: 520)

        MenuBarExtra(isInserted: $showsMenuBarIcon) {
            MonitoringMenu()
                .environment(env)
        } label: {
            MonitoringMenuIcon(status: env.monitor.overallStatus, danger: !DangerAlertCenter.shared.active.isEmpty)
        }

        Settings {
            SettingsView()
                .environment(env)
                .environment(env.lock)
        }
    }
}

/// Shows the lock screen until the vault is unlocked.
struct RootView: View {
    @Environment(LockController.self) private var lock
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if lock.isLocked {
                LockView()
            } else {
                MainView()
            }
        }
        .animation(.easeInOut(duration: 0.15), value: lock.isLocked)
        .onAppear {
            let openWindow = openWindow
            DangerAlertCenter.shared.openMonitoring = {
                openWindow(id: "monitoring")
                NSApp.activate()
            }
        }
    }
}
