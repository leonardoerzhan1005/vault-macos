import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            SecuritySettingsView()
                .tabItem { Label("Security", systemImage: "lock") }
        }
        .frame(width: 460)
    }
}

struct SecuritySettingsView: View {
    @Environment(LockController.self) private var lock
    @AppStorage(LockSettings.autoLockMinutesKey) private var autoLockMinutes = 10
    @AppStorage(LockSettings.lockOnSleepKey) private var lockOnSleep = true
    @AppStorage(LockSettings.lockOnScreenLockKey) private var lockOnScreenLock = true

    var body: some View {
        Form {
            Picker("Lock after inactivity", selection: $autoLockMinutes) {
                Text("1 minute").tag(1)
                Text("5 minutes").tag(5)
                Text("10 minutes").tag(10)
                Text("15 minutes").tag(15)
                Text("30 minutes").tag(30)
                Text("1 hour").tag(60)
                Text("Never").tag(0)
            }
            Toggle("Lock when the Mac sleeps", isOn: $lockOnSleep)
            Toggle("Lock when the screen locks", isOn: $lockOnScreenLock)
            LabeledContent("Touch ID reuse") {
                Text("5 minutes").foregroundStyle(.secondary)
            }
            LabeledContent("Copied passwords") {
                Text("Cleared after 30 seconds").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Lock Now") { lock.lock(reason: .manual) }
                    .disabled(lock.isLocked)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
