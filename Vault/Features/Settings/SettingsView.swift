import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            SecuritySettingsView()
                .tabItem { Label("Security", systemImage: "lock") }
            TransferSettingsView()
                .tabItem { Label("Transfers", systemImage: "arrow.up.arrow.down") }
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

enum TransferSettings {
    static let maxConcurrentKey = "maxConcurrentTransfers"
}

struct TransferSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage(TransferSettings.maxConcurrentKey) private var maxConcurrent = 3

    var body: some View {
        Form {
            Picker("Simultaneous transfers", selection: $maxConcurrent) {
                ForEach([1, 2, 3, 4, 6, 8], id: \.self) { Text("\($0)").tag($0) }
            }
            LabeledContent("Interrupted transfers") {
                Text("Resume automatically after reconnecting").foregroundStyle(.secondary)
            }
            LabeledContent("Notifications") {
                Text("When a large transfer finishes in the background").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
        .onChange(of: maxConcurrent) { _, value in
            let manager = env.transfers.manager
            Task { await manager.setMaxConcurrent(value) }
        }
    }
}

struct GeneralSettingsView: View {
    @AppStorage(SessionTabs.openInTabsKey) private var openInTabs = true
    @AppStorage(RemoteEditController.editorKey) private var editorPath = ""

    var body: some View {
        Form {
            Toggle("Open servers in tabs", isOn: $openInTabs)
            LabeledContent("Editor for “Edit”") {
                HStack {
                    Text(editorPath.isEmpty ? "Default app for the file type" : FileManager.default.displayName(atPath: editorPath))
                        .foregroundStyle(.secondary)
                    if !editorPath.isEmpty {
                        Button("Reset") { editorPath = "" }
                    }
                }
            }
            LabeledContent("Shortcuts") {
                Text("⌘K go to · Space Quick Look · ⌘E edit · ⌘T new tab").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}
