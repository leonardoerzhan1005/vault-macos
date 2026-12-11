import Foundation
import ServiceManagement
import VaultModels

/// "Open Vault at login" through SMAppService (works in the sandbox; macOS shows it in
/// System Settings → General → Login Items, where it can be turned off too).
@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// Returns the resulting state.
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled { try SMAppService.mainApp.register() }
            } else if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            Log.vault.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
        }
        return isEnabled
    }

    /// Monitoring should survive a restart: turned on once, on the first launch with
    /// this feature. After that the user's choice in Settings (or System Settings) stands.
    static func enableOnFirstLaunch() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: MonitorSettings.loginItemConfiguredKey) else { return }
        defaults.set(true, forKey: MonitorSettings.loginItemConfiguredKey)
        set(true)
    }
}
