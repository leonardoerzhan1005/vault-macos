import AppKit
import SwiftUI
import VaultSecurity

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            SecuritySettingsView()
                .tabItem { Label("Security", systemImage: "lock") }
            TransferSettingsView()
                .tabItem { Label("Transfers", systemImage: "arrow.up.arrow.down") }
            EditorSettingsView()
                .tabItem { Label("Editor", systemImage: "chevron.left.forwardslash.chevron.right") }
            MonitorSettingsView()
                .tabItem { Label("Monitoring", systemImage: "bell.badge") }
            AgentSettingsView()
                .tabItem { Label("SSH Agent", systemImage: "key.horizontal") }
            KnownHostsSettingsView()
                .tabItem { Label("Known Hosts", systemImage: "checkmark.shield") }
        }
        .frame(width: 560)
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
    @AppStorage(TerminalApp.key) private var terminalApp = TerminalApp.terminal.rawValue

    var body: some View {
        Form {
            Toggle("Open servers in tabs", isOn: $openInTabs)
            Picker("Terminal app", selection: $terminalApp) {
                ForEach(TerminalApp.allCases) { app in
                    Text(app.title).tag(app.rawValue).disabled(app.url == nil)
                }
            }
            LabeledContent("App for “Edit With…”") {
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

struct AgentSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var enabled = UserDefaults.standard.bool(forKey: AgentService.enabledKey)

    var body: some View {
        let agent = env.agent
        Form {
            Toggle("Run Vault's SSH agent", isOn: $enabled)
                .onChange(of: enabled) { _, value in agent.isEnabled = value }
            LabeledContent("Status") {
                if let error = agent.errorMessage {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(agent.isRunning ? "Running" : "Off").foregroundStyle(.secondary)
                }
            }
            Section {
                Text(agent.configSnippet)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(agent.configSnippet, forType: .string)
                    }
                }
            } header: {
                Text("Add to ~/.ssh/config")
            } footer: {
                Text("ssh, git and other tools then sign in with the keys stored in Vault. Every signature asks for Touch ID, and nothing is offered while Vault is locked or not running.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

struct KnownHostsSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var entries: [KnownHostRow] = []
    @State private var selection: Set<KnownHostRow.ID> = []

    struct KnownHostRow: Identifiable, Hashable {
        var id: String { "\(host) \(keyType)" }
        let host: String
        let keyType: String
        let fingerprint: String
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Servers whose identity you confirmed. Remove one to be asked again on the next connection.")
                .foregroundStyle(.secondary)
            Table(entries, selection: $selection) {
                TableColumn("Host", value: \.host)
                TableColumn("Key", value: \.keyType).width(min: 90, ideal: 130)
                TableColumn("Fingerprint", value: \.fingerprint)
            }
            .frame(minHeight: 240)
            HStack {
                Button("Remove") { remove() }
                    .disabled(selection.isEmpty)
                Spacer()
                Text("\(entries.count) keys").foregroundStyle(.secondary)
            }
        }
        .padding()
        .task { await reload() }
    }

    private func reload() async {
        let all = (try? await env.knownHosts.allEntries()) ?? []
        entries = all.map { KnownHostRow(host: $0.host, keyType: $0.key.keyType, fingerprint: $0.key.fingerprint) }
    }

    private func remove() {
        let doomed = entries.filter { selection.contains($0.id) }
        let store = env.knownHosts
        Task {
            for entry in doomed {
                try? await store.forget(hostEntry: entry.host, keyType: entry.keyType)
            }
            selection = []
            await reload()
        }
    }
}
