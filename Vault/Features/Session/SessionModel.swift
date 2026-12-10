import AppKit
import Foundation
import Observation
import VaultCache
import VaultLocal
import VaultModels
import VaultSecurity
import VaultSFTP
import VaultStore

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
    private(set) var connectError: String?
    private(set) var hostKeyChallenge: HostKeyChallenge?
    var layout: PaneLayout = .dual
    var activeKind: PaneKind = .remote
    var confirmation: PendingConfirmation?
    var permissionsRequest: PermissionsRequest?

    @ObservationIgnored private var session: SSHSession?
    @ObservationIgnored private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored var onVisit: ((RemotePath) -> Void)?
    @ObservationIgnored weak var env: AppEnvironment?

    init(target: SessionTarget) {
        self.target = target
        let start: RemotePath
        if !target.localStartPath.isEmpty, FolderAccess.shared.canAccess(RemotePath(target.localStartPath)) {
            start = RemotePath(target.localStartPath)
        } else {
            start = RemotePath(FolderAccess.shared.downloads.path)
        }
        localPane = FilePaneModel(
            kind: .local, fileSystem: LocalFileSystem(), cache: DirectoryCache(diskDirectory: nil),
            cacheID: UUID(), start: start)
    }

    var activePane: FilePaneModel? {
        if layout == .single { return remotePane }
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
        let session = SSHSession(
            endpoint: target.endpoint,
            knownHosts: env.knownHosts,
            credential: { try await Self.credential(for: target, secrets: secrets, keys: keys) },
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
            let start = target.remoteStartPath.isEmpty
                ? try await session.homeDirectory()
                : RemotePath(target.remoteStartPath)
            let pane = FilePaneModel(
                kind: .remote, fileSystem: SFTPFileSystem(session: session), cache: env.directoryCache,
                cacheID: target.connectionID, start: start)
            pane.onVisit = { [weak self] path in self?.onVisit?(path) }
            remotePane = pane
            pane.start()
        } catch {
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
                await self.runAsync("Could not delete") { try await pane.delete(items) }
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
            break  // Stage 6.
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
        let existing = Set(destination.allItems.map(\.name))
        let clashes = items.filter { existing.contains($0.name) }
        let work: @MainActor () async -> Void = {
            await self.runAsync(pane.kind == .remote ? "Download failed" : "Upload failed") {
                for item in items {
                    let target = destination.path.appending(item.name)
                    if clashes.contains(where: { $0.path == item.path }) {
                        try await destination.fileSystem.delete(target, recursive: true)
                    }
                    try await FileCopier.copy(item, to: target, from: pane.fileSystem, into: destination.fileSystem)
                }
                await destination.reloadNow()
            }
        }
        let toProduction = destination.kind == .remote && target.isProduction
        if !clashes.isEmpty {
            confirm("Replace \(clashes.count) existing item(s)?",
                    clashes.prefix(5).map(\.name).joined(separator: ", ") + (clashes.count > 5 ? "…" : "")
                        + (toProduction ? "\n\nThis is a PRODUCTION server." : ""),
                    "Replace", destructive: true, work)
        } else if toProduction {
            confirm("Upload to a production server?", "\(items.count) item(s) will be uploaded to \(destination.path) on \(target.name).",
                    "Upload", destructive: false, work)
        } else {
            Task { await work() }
        }
    }

    private func openFile(_ item: RemoteItem, in pane: FilePaneModel) {
        if pane.kind == .local {
            NSWorkspace.shared.open(URL(fileURLWithPath: item.path.string))
            return
        }
        run("Could not open the file") {
            let dir = FileManager.default.temporaryDirectory.appending(path: "Open-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let local = dir.appending(path: item.name)
            try await pane.fileSystem.download(item.path, to: local, offset: 0, progress: { _ in })
            NSWorkspace.shared.open(local)
        }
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
        confirmation = PendingConfirmation(
            title: title, message: message, confirmTitle: confirmTitle, isDestructive: destructive, action: action)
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

    private nonisolated static func credential(
        for target: SessionTarget, secrets: SecretStore, keys: KeyStore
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
            throw VaultError.remote("SSH agent sign-in is not available yet. Choose a password or a key for this server.")
        }
    }
}
