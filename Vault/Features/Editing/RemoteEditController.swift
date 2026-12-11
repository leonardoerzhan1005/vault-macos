import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers
import VaultModels

/// One remote file open in an external editor.
@MainActor
@Observable
final class EditSession: Identifiable {
    enum State: Equatable {
        case downloading
        case watching
        case uploading
        case synced(Date)
        case failed(String)
        case waitingForConfirmation
    }

    let id = UUID()
    let remotePath: RemotePath
    let localURL: URL
    var state: State = .downloading

    @ObservationIgnored let fileSystem: any RemoteFileSystem
    @ObservationIgnored var watcher: FileWatcher?
    /// Local modification date of the last version that is on the server.
    @ObservationIgnored var syncedLocalDate: Date?
    /// What the server reported after our last download/upload; a difference means someone else changed it.
    @ObservationIgnored var serverSize: Int64 = 0
    @ObservationIgnored var serverModified: Date?
    @ObservationIgnored var pending: Task<Void, Never>?
    @ObservationIgnored var isUploading = false
    @ObservationIgnored var uploadAgain = false
    @ObservationIgnored var overwriteServerChanges = false
    @ObservationIgnored var productionConfirmed = false

    var name: String { remotePath.lastComponent }

    init(remotePath: RemotePath, localURL: URL, fileSystem: any RemoteFileSystem) {
        self.remotePath = remotePath
        self.localURL = localURL
        self.fileSystem = fileSystem
    }
}

/// "Edit in…": downloads a remote file, opens it in an editor, and uploads it every time the
/// editor saves. Uploads overwrite the file in place, so the server keeps its permissions.
@MainActor
@Observable
final class RemoteEditController {
    private(set) var sessions: [EditSession] = []

    @ObservationIgnored let isProduction: Bool
    @ObservationIgnored let serverName: String
    /// Asks the user (title, message, button, action).
    @ObservationIgnored var confirm: ((String, String, String, @escaping @MainActor () async -> Void) -> Void)?

    static let editorKey = "preferredEditorPath"

    init(isProduction: Bool, serverName: String) {
        self.isProduction = isProduction
        self.serverName = serverName
    }

    var preferredEditor: URL? {
        get {
            UserDefaults.standard.string(forKey: Self.editorKey).map { URL(fileURLWithPath: $0) }
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        set { UserDefaults.standard.set(newValue?.path, forKey: Self.editorKey) }
    }

    func edit(_ item: RemoteItem, fileSystem: any RemoteFileSystem, with app: URL?) async throws {
        if let existing = sessions.first(where: { $0.remotePath == item.path }) {
            open(existing.localURL, with: app)
            return
        }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Editing/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let session = EditSession(
            remotePath: item.path, localURL: folder.appending(path: item.name), fileSystem: fileSystem)
        sessions.append(session)
        do {
            try await fileSystem.download(item.path, to: session.localURL, offset: 0, progress: { _ in })
            let fresh = try await fileSystem.stat(item.path)
            session.serverSize = fresh.size
            session.serverModified = fresh.modified
            session.syncedLocalDate = Self.modificationDate(of: session.localURL)
            session.state = .watching
        } catch {
            stop(session)
            throw error
        }
        // The window closed while the file was downloading: don't open or watch it.
        guard sessions.contains(where: { $0 === session }) else { return }
        session.watcher = FileWatcher(url: session.localURL) { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session else { return }
                self.scheduleSync(session)
            }
        }
        open(session.localURL, with: app)
    }

    func stop(_ session: EditSession) {
        session.pending?.cancel()
        session.watcher?.stop()
        sessions.removeAll { $0 === session }
        try? FileManager.default.removeItem(at: session.localURL.deletingLastPathComponent())
    }

    func stopAll() {
        for session in sessions { stop(session) }
    }

    func syncNow(_ session: EditSession) {
        session.syncedLocalDate = nil
        Task { await sync(session) }
    }

    // MARK: Sync

    /// Editors write in bursts; wait for a short quiet period before uploading.
    private func scheduleSync(_ session: EditSession) {
        session.pending?.cancel()
        session.pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.sync(session)
        }
    }

    private func sync(_ session: EditSession) async {
        guard sessions.contains(where: { $0 === session }) else { return }
        guard let localDate = Self.modificationDate(of: session.localURL), localDate != session.syncedLocalDate else { return }
        if session.isUploading {
            session.uploadAgain = true
            return
        }
        // Claim the upload before the first await: two quick saves on a slow server
        // must not both pass this point and write the same remote file at once.
        session.isUploading = true
        let fs = session.fileSystem
        if !session.overwriteServerChanges, let current = try? await fs.stat(session.remotePath),
           current.size != session.serverSize || current.modified != session.serverModified {
            session.isUploading = false
            session.uploadAgain = false
            session.state = .waitingForConfirmation
            confirm?("“\(session.name)” changed on the server",
                     "Someone changed it on \(serverName) after you opened it. Uploading replaces their version with yours.",
                     "Upload Mine") { [weak self] in
                session.overwriteServerChanges = true
                await self?.sync(session)
            }
            return
        }
        if isProduction && !session.productionConfirmed {
            session.isUploading = false
            session.uploadAgain = false
            session.state = .waitingForConfirmation
            confirm?("Save to a production server?",
                     "“\(session.name)” will be uploaded to \(serverName) every time you save it in the editor.",
                     "Upload") { [weak self] in
                session.productionConfirmed = true
                await self?.sync(session)
            }
            return
        }
        session.state = .uploading
        do {
            try await fs.upload(session.localURL, to: session.remotePath, offset: 0, progress: { _ in })
            let fresh = try await fs.stat(session.remotePath)
            session.serverSize = fresh.size
            session.serverModified = fresh.modified
            session.syncedLocalDate = localDate
            session.overwriteServerChanges = false
            session.state = .synced(Date())
        } catch {
            session.state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
        session.isUploading = false
        if session.uploadAgain {
            session.uploadAgain = false
            await sync(session)
        }
    }

    // MARK: Helpers

    private func open(_ url: URL, with app: URL?) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let application = app ?? preferredEditor ?? NSWorkspace.shared.urlForApplication(toOpen: url)
            ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration, completionHandler: nil)
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// "Edit With…": lets the user pick an app and remembers it.
    func chooseEditor() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose an Editor"
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        preferredEditor = url
        return url
    }
}
