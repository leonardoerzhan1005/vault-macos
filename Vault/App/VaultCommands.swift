import SwiftUI

struct VaultCommands: Commands {
    let env: AppEnvironment
    let lock: LockController

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Connection") { env.activeSheet = .newConnection }
                .keyboardShortcut("n")
                .disabled(lock.isLocked)
        }
        CommandGroup(after: .importExport) {
            Button("Import Hosts from SSH Config…") { env.activeSheet = .importSSHConfig }
                .disabled(lock.isLocked)
            Divider()
            Button("Export Encrypted Backup…") { env.activeSheet = .exportBackup }
                .disabled(lock.isLocked)
            Button("Import Encrypted Backup…") { env.activeSheet = .importBackup }
                .disabled(lock.isLocked)
        }
        CommandMenu("Vault") {
            Button("SSH Keys…") { env.activeSheet = .keys }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(lock.isLocked)
            Divider()
            Button("Lock Vault") { lock.lock(reason: .manual) }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(lock.isLocked)
        }
    }
}
