import AppKit
import Foundation
import Observation
import UserNotifications
import VaultAudit
import VaultModels
import VaultSyntax

/// One file open in the built-in editor. The text lives in the text view; the document
/// loads it, tracks unsaved changes and writes it back to the server (or the Mac).
@MainActor
@Observable
final class EditorDocument: Identifiable {
    enum State: Equatable {
        case loading
        case ready
        case saving
        case failed(String)
    }

    /// Larger files are opened with "Edit With…" in another app.
    static let maxSize: Int64 = 8 * 1024 * 1024

    let id = UUID()
    let path: RemotePath
    let isLocal: Bool
    var language: SyntaxLanguage
    private(set) var state: State = .loading
    private(set) var isDirty = false
    private(set) var lastSaved: Date?
    private(set) var saveError: String?
    var caretLine = 1
    var caretColumn = 1
    var lineCount = 1

    @ObservationIgnored let fileSystem: any RemoteFileSystem
    /// Own undo history per document (the window's would mix documents).
    @ObservationIgnored let undoManager = UndoManager()
    /// Text as loaded; the text view takes it once.
    @ObservationIgnored private(set) var loadedText = ""
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored var productionConfirmed = false
    @ObservationIgnored private var serverSize: Int64 = 0
    @ObservationIgnored private var serverModified: Date?
    @ObservationIgnored private var editGeneration = 0
    /// The live text view and its delegate, kept while the document is open so switching
    /// documents keeps text, caret, scroll position and undo.
    @ObservationIgnored var editorCoordinator: AnyObject?

    var name: String { path.lastComponent }

    init(path: RemotePath, isLocal: Bool, fileSystem: any RemoteFileSystem) {
        self.path = path
        self.isLocal = isLocal
        self.fileSystem = fileSystem
        language = SyntaxLanguage.detect(fileName: path.lastComponent)
    }

    private static let textExtensions: Set<String> = ["txt", "text", "log", "csv", "tsv", "out", "err", "lock", "pem", "pub", "crt"]

    /// Double-click opens these in the editor; other files open in their app.
    static func prefersEditor(_ item: RemoteItem) -> Bool {
        let ext = (item.name as NSString).pathExtension.lowercased()
        if SyntaxLanguage.detect(fileName: item.name) != .plain { return item.size <= maxSize }
        if textExtensions.contains(ext) { return item.size <= maxSize }
        return ext.isEmpty && item.size < 512 * 1024
    }

    func markEdited() {
        editGeneration += 1
        if !isDirty { isDirty = true }
        EditorRegistry.shared.changed()
    }

    // MARK: Load / save

    func load() async {
        state = .loading
        do {
            let info = try await fileSystem.stat(path)
            guard info.size <= Self.maxSize else {
                throw VaultError.remote("“\(name)” is larger than 8 MB. Use Edit With… to open it in another app.")
            }
            let data = try await Self.read(path, from: fileSystem)
            guard let text = TextEditing.decodeText(data) else {
                throw VaultError.remote("“\(name)” is not UTF-8 text. Use Edit With… to open it in another app.")
            }
            serverSize = info.size
            serverModified = info.modified
            loadedText = text
            state = .ready
        } catch {
            state = .failed(Self.message(error))
        }
    }

    /// True when someone changed the file after it was opened or last saved here.
    func changedOnServer() async -> Bool {
        guard let current = try? await fileSystem.stat(path) else { return false }
        return current.size != serverSize || current.modified != serverModified
    }

    /// Uploads the current text in place (the server keeps the file's permissions).
    func write() async throws {
        guard let text = textView?.string else { return }
        let generation = editGeneration
        state = .saving
        saveError = nil
        defer { if state == .saving { state = .ready } }
        let temp = FileManager.default.temporaryDirectory.appending(path: "vault-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            if isLocal {
                // In place, so the file keeps its permissions and extended attributes.
                try Data(text.utf8).write(to: URL(fileURLWithPath: path.string))
            } else {
                try Data(text.utf8).write(to: temp)
                try await fileSystem.upload(temp, to: path, offset: 0, progress: { _ in })
            }
            let fresh = try await fileSystem.stat(path)
            serverSize = fresh.size
            serverModified = fresh.modified
            lastSaved = Date()
            // Typing during the upload keeps the document dirty.
            if generation == editGeneration { isDirty = false }
            EditorRegistry.shared.changed()
        } catch {
            saveError = Self.message(error)
            throw error
        }
    }

    private static func read(_ path: RemotePath, from fs: any RemoteFileSystem) async throws -> Data {
        let temp = FileManager.default.temporaryDirectory.appending(path: "vault-open-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await fs.download(path, to: temp, offset: 0, progress: { _ in })
        return try Data(contentsOf: temp)
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// Every open document, so quitting can warn about unsaved changes.
@MainActor
final class EditorRegistry {
    static let shared = EditorRegistry()
    private var documents: [WeakDocument] = []

    private struct WeakDocument {
        weak var document: EditorDocument?
    }

    func register(_ document: EditorDocument) {
        documents.removeAll { $0.document == nil }
        documents.append(WeakDocument(document: document))
    }

    func changed() {
        documents.removeAll { $0.document == nil }
    }

    var unsaved: [EditorDocument] {
        documents.compactMap(\.document).filter(\.isDirty)
    }
}

/// Asks before quitting with unsaved editor documents.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        SirenSound.install()
    }

    /// Show site-down / certificate alerts even while Vault is the frontmost app. Danger
    /// alerts already sound in the red window, so their banner stays quiet here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let severity = notification.request.content.userInfo["severity"] as? Int
        return severity == MonitorAlert.Severity.danger.rawValue ? [.banner, .list] : [.banner, .list, .sound]
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = EditorRegistry.shared.unsaved
        guard !unsaved.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = unsaved.count == 1
            ? "“\(unsaved[0].name)” has unsaved changes."
            : "\(unsaved.count) documents have unsaved changes."
        alert.informativeText = "If you quit now, your changes will be lost."
        alert.addButton(withTitle: "Review Changes")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
