import AppKit
import SwiftUI

struct VaultCommands: Commands {
    let env: AppEnvironment
    let lock: LockController
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.session) private var session

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Connection") { env.activeSheet = .newConnection }
                .keyboardShortcut("n")
                .disabled(lock.isLocked)
            Button("New Tab") {
                if let session {
                    openWindow(id: "session", value: SessionRequest(
                        connectionID: session.target.connectionID, path: session.remotePane?.path.string))
                }
            }
            .keyboardShortcut("t")
            .disabled(lock.isLocked || session == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { session?.saveSelectedDocument() }
                .keyboardShortcut("s")
                .disabled(lock.isLocked || session?.selectedDocument?.isDirty != true)
            Button("Close Document") {
                if let session, let document = session.selectedDocument { session.closeDocument(document) }
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
            .disabled(session?.selectedDocument == nil)
        }
        CommandMenu("Text") {
            Button("Toggle Comment") { NSApp.sendAction(#selector(CodeTextView.toggleComment(_:)), to: nil, from: nil) }
                .keyboardShortcut("/")
                .disabled(session?.selectedDocument == nil)
            Button("Shift Right") { NSApp.sendAction(#selector(CodeTextView.shiftRight(_:)), to: nil, from: nil) }
                .keyboardShortcut("]")
                .disabled(session?.selectedDocument == nil)
            Button("Shift Left") { NSApp.sendAction(#selector(CodeTextView.shiftLeft(_:)), to: nil, from: nil) }
                .keyboardShortcut("[")
                .disabled(session?.selectedDocument == nil)
            Divider()
            Button("Show Files") { session?.showFiles() }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(session?.selectedDocument == nil)
        }
        CommandGroup(after: .sidebar) {
            Button("Go to…") {
                PaletteController.shared.toggle(env: env, session: session, openWindow: openWindow)
            }
            .keyboardShortcut("k")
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
            Button("Monitoring") { openWindow(id: "monitoring") }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Lock Vault") { lock.lock(reason: .manual) }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(lock.isLocked)
        }
    }
}
