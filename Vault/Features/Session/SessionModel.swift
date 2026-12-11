import AppKit
import SwiftData
import Foundation
import Observation
import VaultAudit
import VaultCache
import VaultLocal
import VaultModels
import VaultSecurity
@_spi(Audit) import VaultSFTP
import VaultStore
import VaultTransfers

/// What a session window needs to know about its server, copied out of SwiftData.
struct SessionTarget: Sendable, Equatable {
    let connectionID: UUID
    let name: String
    let endpoint: SSHEndpoint
    let authType: AuthType
    let keyRef: UUID?
    let isProduction: Bool
    let color: ColorTag
    let remoteStartPath: String
    let localStartPath: String

    init(_ connection: Connection) {
        connectionID = connection.id
        name = connection.name
        endpoint = SSHEndpoint(host: connection.host, port: connection.port, username: connection.username)
        authType = connection.authType
        keyRef = connection.keyRef
        isProduction = connection.isProduction
        color = connection.color
        remoteStartPath = connection.remoteStartPath
        localStartPath = connection.localStartPath
    }
}

enum PaneLayout: String {
    case dual, single
}

/// Tabs of the session sidebar (icon strip).
enum SidebarTab: String, CaseIterable {
    case local, transfers, info

    var title: String {
        switch self {
        case .local: "This Mac"
        case .transfers: "Transfers"
        case .info: "Server"
        }
    }

    var symbol: String {
        switch self {
        case .local: "laptopcomputer"
        case .transfers: "arrow.up.arrow.down"
        case .info: "info.circle"
        }
    }
}

struct PendingConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirmTitle: String
    let isDestructive: Bool
    let action: @MainActor () async -> Void
}

struct PermissionsRequest: Identifiable {
    let id = UUID()
    let pane: FilePaneModel
    let items: [RemoteItem]
}

/// View model of one session window: the SSH connection, both panes and file actions.
@MainActor
@Observable
final class SessionModel {
    let target: SessionTarget
    private(set) var state: SessionState = .idle
    private(set) var remotePane: FilePaneModel?
    let localPane: FilePaneModel
    /// Folder to open instead of the server's start folder (recent folders, new tabs).
    let startPath: String?
    let editor: RemoteEditController
    private(set) var connectError: String?
    private(set) var hostKeyChallenge: HostKeyChallenge?
    var layout: PaneLayout = .dual
    var activeKind: PaneKind = .remote
    /// The question on screen. Others wait in `confirmationQueue`, so a background
    /// question (e.g. from an editor upload) never replaces the one being answered.
    private(set) var confirmation: PendingConfirmation?
    @ObservationIgnored private var confirmationQueue: [PendingConfirmation] = []
    @ObservationIgnored private var lastDismissal: ContinuousClock.Instant?
    @ObservationIgnored private var isPresentingSoon = false
    var permissionsRequest: PermissionsRequest?
    /// Conflict shown in the sheet; more may be waiting in `conflictQueue`.
    private(set) var pendingConflict: TransferConflict?
    var sidebarTab: SidebarTab = .local
    /// Files open in the built-in editor (tiles on the shelf).
    private(set) var documents: [EditorDocument] = []
    /// The document shown instead of the file panes; nil shows the files.
    var selectedDocumentID: UUID? {
        didSet { if selectedDocumentID != nil { showsAudit = false; showsLoad = false } }
    }
    /// The Server Audit view instead of the files.
    var showsAudit = false {
        didSet { if showsAudit { showsLoad = false } }
    }
    let audit: ServerAuditModel
    /// The live "Load" view (CPU, memory, disks).
    var showsLoad = false {
        didSet {
            if showsLoad { showsAudit = false; startLoad() } else { load.stop() }
        }
    }
    let load = ServerLoadModel()
    /// Owner id of this window's transfers.
    let windowID = UUID()

    @ObservationIgnored private var session: SSHSession?
    /// The connection, for tools that run a fixed command on it (audit, monitoring setup).
    var sessionForTools: SSHSession? { state == .connected ? session : nil }
    @ObservationIgnored private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored var onVisit: ((RemotePath) -> Void)?
    @ObservationIgnored weak var env: AppEnvironment?
    @ObservationIgnored private var conflictQueue: [(TransferConflict, CheckedContinuation<ConflictResolution, Never>)] = []

    init(target: SessionTarget, startPath: String? = nil) {
        self.target = target
        self.startPath = startPath
        editor = RemoteEditController(isProduction: target.isProduction, serverName: target.name)
        audit = ServerAuditModel()
        let start: RemotePath
        if !target.localStartPath.isEmpty, FolderAccess.shared.canAccess(RemotePath(target.localStartPath)) {
            start = RemotePath(target.localStartPath)
        } else {
            start = RemotePath(FolderAccess.shared.downloads.path)
        }
        localPane = FilePaneModel(
            kind: .local, label: "This Mac", fileSystem: LocalFileSystem(), cache: DirectoryCache(diskDirectory: nil),
            cacheID: UUID(), start: start)
        editor.confirm = { [weak self] title, message, button, action in
            self?.confirm(title, message, button, destructive: false, action)
        }
    }

    var selectedDocument: EditorDocument? {
        guard let selectedDocumentID else { return nil }
        return documents.first { $0.id == selectedDocumentID }
    }

    var activePane: FilePaneModel? {
        if layout == .single || sidebarTab != .local { return remotePane }
        return activeKind == .local ? localPane : remotePane
    }

    func otherPane(than pane: FilePaneModel) -> FilePaneModel? {
        guard layout == .dual else { return nil }
        return pane === localPane ? remotePane : localPane
    }

    // MARK: Connection

    func start(env: AppEnvironment) async {
        guard session == nil else { return }
        self.env = env
        connectError = nil
        localPane.start()
        let target = target
        let secrets = env.secrets
        let keys = env.keys
        let agentKeyIDs = target.authType == .agent ? Self.vaultKeyIDs(env: env) : []
        let session = SSHSession(
            endpoint: target.endpoint,
            knownHosts: env.knownHosts,
            credential: { try await Self.credential(for: target, secrets: secrets, keys: keys, agentKeyIDs: agentKeyIDs) },
            approveHostKey: { [weak self] challenge in
                await self?.askHostKey(challenge) ?? false
            })
        self.session = session
        stateTask = Task { [weak self] in
            for await state in session.states {
                self?.state = state
            }
        }
        do {
            try await session.connect()
            // Retried or closed while connecting: this attempt no longer owns the window.
            guard self.session === session else { return }
            let start: RemotePath
            if let startPath, !startPath.isEmpty {
                start = RemotePath(startPath)
            } else if !target.remoteStartPath.isEmpty {
                start = RemotePath(target.remoteStartPath)
            } else {
                start = try await session.homeDirectory()
            }
            let pane = FilePaneModel(
                kind: .remote, label: target.name, fileSystem: SFTPFileSystem(session: session), cache: env.directoryCache,
                cacheID: target.connectionID, start: start)
            pane.onVisit = { [weak self] path in self?.onVisit?(path) }
            remotePane = pane
            pane.start()
        } catch {
            guard self.session === session else { return }
            connectError = error.localizedDescription
            self.session = nil
            stateTask?.cancel()
        }
    }

    func retry(env: AppEnvironment) async {
        await close()
        await start(env: env)
    }

    func close() async {
        // Transfers use this window's connection; stop them before it goes away.
        if let manager = env?.transfers.manager { await manager.cancelAll(owner: windowID) }
        for (_, continuation) in conflictQueue { continuation.resume(returning: ConflictResolution(action: .skip)) }
        conflictQueue = []
        pendingConflict = nil
        editor.stopAll()
        load.stop()
        stateTask?.cancel()
        hostKeyContinuation?.resume(returning: false)
        hostKeyContinuation = nil
        await session?.close()
        session = nil
    }

    // MARK: Host key

    private func askHostKey(_ challenge: HostKeyChallenge) async -> Bool {
        hostKeyContinuation?.resume(returning: false)
        return await withCheckedContinuation { continuation in
            hostKeyContinuation = continuation
            hostKeyChallenge = challenge
        }
    }

    func answerHostKey(_ trust: Bool) {
        hostKeyChallenge = nil
        hostKeyContinuation?.resume(returning: trust)
        hostKeyContinuation = nil
    }

    // MARK: File actions

    func perform(_ action: FileAction, items: [RemoteItem], in pane: FilePaneModel) {
        activeKind = pane.kind
        let isProductionRemote = pane.kind == .remote && target.isProduction
        switch action {
        case .open:
            guard let item = items.first else { return }
            if item.isDirectoryLike { pane.navigate(to: item.path) } else { openFile(item, in: pane) }
        case .rename:
            guard items.count == 1, let item = items.first else { return }
            if isProductionRemote {
                confirm("Rename on a production server?", "“\(item.name)” on \(target.name) will be renamed.", "Rename", destructive: false) {
                    pane.renamingPath = item.path
                }
            } else {
                pane.renamingPath = item.path
            }
        case .duplicate:
            guard !items.isEmpty else { return }
            run("Could not duplicate") { try await pane.duplicate(items) }
        case .delete:
            guard !items.isEmpty else { return }
            let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
            let message: String
            if pane.kind == .local {
                message = "\(what) will be moved to the Trash."
            } else if isProductionRemote {
                message = "PRODUCTION server \(target.name): \(what) will be deleted permanently, including folder contents. This cannot be undone."
            } else {
                message = "\(what) will be deleted permanently from \(target.name). This cannot be undone."
            }
            confirm(pane.kind == .local ? "Move \(what) to the Trash?" : "Delete \(what)?", message,
                    pane.kind == .local ? "Move to Trash" : "Delete", destructive: true) {
                do {
                    try await pane.delete(items)
                } catch let error as TrashUnavailable {
                    // Never delete for good silently: ask again.
                    self.confirm("Delete immediately?",
                                 "\(error.errorDescription ?? "The items can’t be moved to the Trash.") They will be deleted permanently. This cannot be undone.",
                                 "Delete", destructive: true) {
                        let remaining = items.filter { FileManager.default.fileExists(atPath: $0.path.string) }
                        await self.runAsync("Could not delete") { try await pane.delete(remaining, permanently: true) }
                    }
                } catch {
                    self.env?.present(error, title: "Could not delete")
                }
            }
        case .permissions:
            guard !items.isEmpty else { return }
            permissionsRequest = PermissionsRequest(pane: pane, items: items)
        case .copyPath:
            env?.clipboard.copy(items.map(\.path.string).joined(separator: "\n"))
        case .copyURL:
            env?.clipboard.copy(items.map(url(for:)).joined(separator: "\n"))
        case .newFolder:
            run("Could not create the folder") { try await pane.createFolder() }
        case .newFile:
            run("Could not create the file") { try await pane.createFile() }
        case .transferToOtherPane:
            transfer(items, from: pane)
        case .refresh:
            pane.refresh()
        case .openInTerminal:
            openInTerminal(items, in: pane)
        case .quickLook:
            QuickLookController.shared.toggle(items, pane: pane, connection: target.connectionID) { [weak self] error in
                self?.env?.present(error, title: "Cannot preview")
            }
        case .quickLookFollow:
            QuickLookController.shared.show(items, pane: pane, connection: target.connectionID) { _ in }
        case .edit:
            guard let item = items.first, !item.isDirectoryLike else { return }
            openInEditor(item, in: pane)
        case .editWith:
            guard let item = items.first, !item.isDirectoryLike else { return }
            if pane.kind == .local {
                let app = action == .editWith ? editor.chooseEditor() : editor.preferredEditor
                let url = URL(fileURLWithPath: item.path.string)
                if let app {
                    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
                } else {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            let app = action == .editWith ? editor.chooseEditor() : nil
            if action == .editWith && app == nil { return }
            let fs = pane.fileSystem
            run("Could not open the file for editing") { try await self.editor.edit(item, fileSystem: fs, with: app) }
        }
    }

    func applyPermissions(_ request: PermissionsRequest, mode: FilePermissions) {
        let apply: @MainActor () async -> Void = { await self.runAsync("Could not change permissions") { try await request.pane.chmod(request.items, mode: mode) } }
        if request.pane.kind == .remote && target.isProduction {
            confirm("Change permissions on a production server?",
                    "\(request.items.count) item(s) on \(target.name) will get mode \(mode.octal) (\(mode)).",
                    "Change", destructive: true, apply)
        } else {
            Task { await apply() }
        }
    }

    func transferTitle(for pane: FilePaneModel) -> String {
        guard let other = otherPane(than: pane) else { return pane.kind == .remote ? "Download" : "Upload" }
        let folder = other.path.isRoot ? "/" : other.path.lastComponent
        return pane.kind == .remote ? "Download to “\(folder)”" : "Upload to “\(folder)”"
    }

    private func transfer(_ items: [RemoteItem], from pane: FilePaneModel) {
        guard !items.isEmpty, let destination = otherPane(than: pane) else { return }
        enqueue(items, from: pane.endpoint, to: destination, folder: destination.path)
    }

    /// Queues a copy into `folder` of `destination`. Conflicts are asked in this window.
    func enqueue(_ items: [RemoteItem], from source: TransferEndpoint, to destination: FilePaneModel, folder: RemotePath) {
        guard !items.isEmpty, let manager = env?.transfers.manager else { return }
        let requests = items.map { TransferRequest(item: $0, destination: folder.appending($0.name)) }
        let owner = windowID
        let resolver: ConflictResolver = { [weak self] conflict in
            await self?.askConflict(conflict) ?? ConflictResolution(action: .skip)
        }
        let work: @MainActor () async -> Void = {
            let ids = await manager.enqueue(
                requests, from: source, to: destination.endpoint, owner: owner, resolver: resolver)
            for id in ids {
                Task {
                    _ = await manager.waitUntilFinished(id)
                    if destination.path == folder { await destination.reloadNow() }
                }
            }
        }
        if destination.kind == .remote && target.isProduction {
            let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
            confirm("Upload to a production server?", "\(what) will be copied to \(folder) on \(target.name).",
                    "Upload", destructive: false, work)
        } else {
            Task { await work() }
        }
    }

    // MARK: Conflicts

    private func askConflict(_ conflict: TransferConflict) async -> ConflictResolution {
        await withCheckedContinuation { continuation in
            conflictQueue.append((conflict, continuation))
            if pendingConflict == nil { pendingConflict = conflict }
        }
    }

    func answerConflict(_ resolution: ConflictResolution) {
        guard !conflictQueue.isEmpty else { return }
        let (_, continuation) = conflictQueue.removeFirst()
        continuation.resume(returning: resolution)
        pendingConflict = conflictQueue.first?.0
    }

    // MARK: Drag and drop

    func dragWriter(for item: RemoteItem, in pane: FilePaneModel) -> NSPasteboardWriting? {
        if pane.kind == .local { return DragSupport.localWriter(for: item, pane: pane.id) }
        guard let manager = env?.transfers.manager else { return nil }
        return DragSupport.remoteWriter(for: item, pane: pane.id, source: pane.endpoint, manager: manager, owner: windowID)
    }

    func dropHandler(for pane: FilePaneModel) -> FileDropHandler {
        FileDropHandler(
            currentPath: pane.path,
            operation: { [weak self, weak pane] payload, folder in
                guard let self, let pane else { return [] }
                return self.dropOperation(payload, into: folder, on: pane)
            },
            perform: { [weak self, weak pane] payload, folder in
                guard let self, let pane else { return false }
                return self.performDrop(payload, into: folder, on: pane)
            })
    }

    private func dropOperation(_ payload: DropPayload, into folder: RemotePath, on pane: FilePaneModel) -> NSDragOperation {
        switch payload {
        case .items(let paneID, let paths):
            guard let source = PaneRegistry.pane(paneID) else { return [] }
            guard source === pane else { return .copy }
            // Inside one pane a drop moves, like Finder; never into itself or where it already is.
            if paths.allSatisfy({ $0.parent == folder }) { return [] }
            if paths.contains(where: { folder == $0 || folder.string.hasPrefix($0.string + "/") }) { return [] }
            return .move
        case .files(let urls):
            if pane.kind == .local && urls.allSatisfy({ RemotePath($0.path).parent == folder }) { return [] }
            return .copy
        }
    }

    private func performDrop(_ payload: DropPayload, into folder: RemotePath, on pane: FilePaneModel) -> Bool {
        activeKind = pane.kind
        switch payload {
        case .items(let paneID, let paths):
            guard let source = PaneRegistry.pane(paneID) else { return false }
            let wanted = Set(paths)
            let items = source.allItems.filter { wanted.contains($0.path) }
            guard !items.isEmpty else { return false }
            if source === pane {
                move(items, to: folder, in: pane)
            } else {
                enqueue(items, from: source.endpoint, to: pane, folder: folder)
            }
        case .files(let urls):
            let finder = TransferEndpoint(fileSystem: LocalFileSystem(), isLocal: true, label: "This Mac")
            Task {
                var items: [RemoteItem] = []
                for url in urls {
                    if let item = try? await finder.fileSystem.stat(RemotePath(url.path)) { items.append(item) }
                }
                enqueue(items, from: finder, to: pane, folder: folder)
            }
        }
        return true
    }

    private func move(_ items: [RemoteItem], to folder: RemotePath, in pane: FilePaneModel) {
        let work: @MainActor () async -> Void = {
            await self.runAsync("Could not move") {
                for item in items where item.path.parent != folder {
                    try await pane.fileSystem.rename(item.path, to: folder.appending(item.name))
                }
                await pane.reloadNow()
            }
        }
        if pane.kind == .remote && target.isProduction {
            let what = items.count == 1 ? "“\(items[0].name)”" : "\(items.count) items"
            confirm("Move on a production server?", "\(what) will be moved to \(folder) on \(target.name).",
                    "Move", destructive: false, work)
        } else {
            Task { await work() }
        }
    }

    private func openInTerminal(_ items: [RemoteItem], in pane: FilePaneModel) {
        let folder = items.count == 1 && items[0].isDirectoryLike ? items[0].path : pane.path
        if pane.kind == .local {
            TerminalLauncher.openLocal(folder: URL(fileURLWithPath: folder.string, isDirectory: true))
            return
        }
        let agent = env?.agent
        let useAgent = target.authType != .password && agent?.isRunning == true
        do {
            try TerminalLauncher.openSSH(
                endpoint: target.endpoint, folder: folder, identityAgent: useAgent ? agent?.displayPath : nil)
        } catch {
            env?.present(error, title: "Could not open Terminal")
        }
    }

    private func openFile(_ item: RemoteItem, in pane: FilePaneModel) {
        // Text and code open in the editor, so edits go back to the server on save
        // (not into a throwaway preview copy).
        if EditorDocument.prefersEditor(item) {
            openInEditor(item, in: pane)
            return
        }
        if pane.kind == .local {
            NSWorkspace.shared.open(URL(fileURLWithPath: item.path.string))
            return
        }
        let connection = target.connectionID
        run("Could not open the file") {
            let local = try await PreviewCache.localCopy(of: item, from: pane.fileSystem, connection: connection)
            NSWorkspace.shared.open(local)
        }
    }

    // MARK: Editor

    func openInEditor(_ item: RemoteItem, in pane: FilePaneModel) {
        let isLocal = pane.kind == .local
        if let open = documents.first(where: { $0.path == item.path && $0.isLocal == isLocal }) {
            selectedDocumentID = open.id
            return
        }
        guard item.size <= EditorDocument.maxSize else {
            env?.present(VaultError.remote("“\(item.name)” is larger than 8 MB. Use Edit With… to open it in another app."),
                         title: "Cannot open in the editor")
            return
        }
        let document = EditorDocument(path: item.path, isLocal: isLocal, fileSystem: pane.fileSystem)
        EditorRegistry.shared.register(document)
        documents.append(document)
        selectedDocumentID = document.id
        Task { await document.load() }
    }

    func showFiles() {
        selectedDocumentID = nil
        showsAudit = false
        showsLoad = false
    }

    func showLoad() {
        selectedDocumentID = nil
        showsLoad = true
    }

    /// The Load view was opened before the connection was ready.
    func resumeLoadIfNeeded() {
        if showsLoad && !load.isRunning { startLoad() }
    }

    /// Polls the server's load while the Load view is open (stops when it closes).
    private func startLoad() {
        guard let session, state == .connected else { return }
        let command = ServerStats.command
        let monitor = env?.monitor
        let connectionID = target.connectionID
        let name = target.name
        load.start({ try await session.execute(command) }) { stats in
            monitor?.record(stats, connectionID: connectionID, server: name)
        }
    }

    func showAudit() {
        selectedDocumentID = nil
        showsAudit = true
        if audit.phase == .idle { runAudit() }
    }

    /// Runs the read-only audit script over this window's connection.
    func runAudit() {
        guard let session, state == .connected else {
            env?.present(VaultError.notConnected, title: "Can’t run the audit")
            return
        }
        let command = AuditScript.command
        let audit = audit
        Task {
            await audit.run(sshHost: target.endpoint.host) { try await session.execute(command) }
            // Keep watching the sites it found (notifications when one goes down).
            env?.monitor.adopt(monitoredSites(audit.targets.values))
        }
    }

    func monitoredSites(_ found: some Sequence<SiteTarget>) -> [MonitoredSite] {
        found.map { MonitoredSite(host: $0.host, port: $0.port, tls: $0.tls, server: target.name, connectionID: target.connectionID) }
            .sorted { $0.host < $1.host }
    }

    /// Path-bar click in the editor: back to the files, in that folder.
    func showFiles(at folder: RemotePath, local: Bool) {
        selectedDocumentID = nil
        showsAudit = false
        showsLoad = false
        if local {
            layout = .dual
            sidebarTab = .local
            localPane.navigate(to: folder)
        } else {
            remotePane?.navigate(to: folder)
        }
    }

    func saveSelectedDocument() {
        if let selectedDocument { saveDocument(selectedDocument) }
    }

    func saveDocument(_ document: EditorDocument) {
        guard document.state == .ready else { return }
        Task {
            if await document.changedOnServer() {
                let place = document.isLocal ? "on this Mac" : "on \(target.name)"
                confirm("“\(document.name)” changed \(place)",
                        "Someone changed it after you opened it here. Saving replaces their version with yours.",
                        "Save Anyway", destructive: true) {
                    await self.write(document)
                }
                return
            }
            await write(document)
        }
    }

    private func write(_ document: EditorDocument) async {
        if !document.isLocal && target.isProduction && !document.productionConfirmed {
            confirm("Save to a production server?",
                    "“\(document.name)” will be uploaded to \(target.name). Vault asks once per open document.",
                    "Save", destructive: false) {
                document.productionConfirmed = true
                await self.write(document)
            }
            return
        }
        await runAsync("Could not save “\(document.name)”") { try await document.write() }
        let pane = document.isLocal ? localPane : remotePane
        if let pane, pane.path == document.path.parent { await pane.reloadNow() }
    }

    func closeDocument(_ document: EditorDocument) {
        if document.isDirty {
            let alert = NSAlert()
            alert.messageText = "Do you want to save the changes you made to “\(document.name)”?"
            alert.informativeText = "Your changes will be lost if you don’t save them."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Don’t Save")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                Task {
                    await write(document)
                    if !document.isDirty { removeDocument(document) }
                }
                return
            case .alertThirdButtonReturn:
                break
            default:
                return
            }
        }
        removeDocument(document)
    }

    private func removeDocument(_ document: EditorDocument) {
        guard let index = documents.firstIndex(where: { $0 === document }) else { return }
        documents.remove(at: index)
        document.editorCoordinator = nil
        if selectedDocumentID == document.id {
            selectedDocumentID = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].id
        }
    }

    /// The window is closing: offer to save documents with changes first.
    func saveDocumentsBeforeClosing() async {
        let unsaved = documents.filter(\.isDirty)
        guard !unsaved.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = unsaved.count == 1
            ? "Save the changes to “\(unsaved[0].name)” before closing?"
            : "Save the changes to \(unsaved.count) documents before closing?"
        alert.informativeText = "The window is closing. Unsaved changes will be lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for document in unsaved {
            // The sheet can't be shown any more (the window is closing): ask with alerts.
            if !document.isLocal && target.isProduction && !document.productionConfirmed {
                guard Self.ask("Save “\(document.name)” to the production server \(target.name)?", "Save") else { continue }
                document.productionConfirmed = true
            }
            if await document.changedOnServer() {
                guard Self.ask("“\(document.name)” changed on the server after you opened it. Replace it with your version?",
                               "Save Anyway") else { continue }
            }
            await runAsync("Could not save “\(document.name)”") { try await document.write() }
        }
    }

    private static func ask(_ question: String, _ confirmTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Don’t Save")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func url(for item: RemoteItem) -> String {
        var components = URLComponents()
        components.scheme = "sftp"
        components.user = target.endpoint.username
        components.host = target.endpoint.host
        if target.endpoint.port != 22 { components.port = target.endpoint.port }
        components.path = item.path.string
        return components.string ?? item.path.string
    }

    private func confirm(
        _ title: String, _ message: String, _ confirmTitle: String, destructive: Bool,
        _ action: @escaping @MainActor () async -> Void
    ) {
        confirmationQueue.append(PendingConfirmation(
            title: title, message: message, confirmTitle: confirmTitle, isDestructive: destructive, action: action))
        presentNextConfirmation()
    }

    /// Called when the dialog closes (answered or cancelled).
    func dismissConfirmation() {
        confirmation = nil
        lastDismissal = .now
        presentNextConfirmation()
    }

    private func presentNextConfirmation() {
        guard confirmation == nil, !isPresentingSoon, !confirmationQueue.isEmpty else { return }
        // Right after a dialog closes, wait for its animation, or AppKit drops the next one.
        if let lastDismissal, ContinuousClock.now - lastDismissal < .milliseconds(400) {
            isPresentingSoon = true
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self else { return }
                self.isPresentingSoon = false
                self.presentNextConfirmation()
            }
            return
        }
        confirmation = confirmationQueue.removeFirst()
    }

    private func run(_ failureTitle: String, _ body: @escaping @MainActor () async throws -> Void) {
        Task { await runAsync(failureTitle, body) }
    }

    private func runAsync(_ failureTitle: String, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
        } catch {
            env?.present(error, title: failureTitle)
        }
    }

    // MARK: Credentials

    /// Every key in the vault for "Agent" sign-in; Secure Enclave keys last, since each
    /// attempt with them asks for Touch ID.
    private static func vaultKeyIDs(env: AppEnvironment) -> [UUID] {
        let descriptor = FetchDescriptor<SSHKeyRecord>(sortBy: [SortDescriptor(\.createdAt)])
        let records = (try? env.modelContainer.mainContext.fetch(descriptor)) ?? []
        return records.filter { !$0.isSecureEnclave }.map(\.id) + records.filter(\.isSecureEnclave).map(\.id)
    }

    private nonisolated static func credential(
        for target: SessionTarget, secrets: SecretStore, keys: KeyStore, agentKeyIDs: [UUID]
    ) async throws -> SSHCredential {
        switch target.authType {
        case .password:
            guard let password = try await secrets.password(for: target.connectionID, reason: "connect to \(target.name)") else {
                throw VaultError.remote("No password is saved for this server. Edit the server and enter it.")
            }
            return .password(password)
        case .key:
            guard let keyRef = target.keyRef else { throw VaultError.keyMalformed }
            return .privateKey(try await keys.material(for: keyRef, reason: "connect to \(target.name)"))
        case .agent:
            var materials: [SSHPrivateKeyMaterial] = []
            for id in agentKeyIDs {
                materials.append(try await keys.material(for: id, reason: "connect to \(target.name)"))
            }
            return .privateKeys(materials)
        }
    }
}
