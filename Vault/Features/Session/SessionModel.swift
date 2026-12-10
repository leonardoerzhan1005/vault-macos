import Foundation
import Observation
import VaultCache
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

    init(_ connection: Connection) {
        connectionID = connection.id
        name = connection.name
        endpoint = SSHEndpoint(host: connection.host, port: connection.port, username: connection.username)
        authType = connection.authType
        keyRef = connection.keyRef
        isProduction = connection.isProduction
        color = connection.color
        remoteStartPath = connection.remoteStartPath
    }
}

/// View model of one session window: the SSH connection, its state and the remote pane.
@MainActor
@Observable
final class SessionModel {
    let target: SessionTarget
    private(set) var state: SessionState = .idle
    private(set) var pane: FilePaneModel?
    private(set) var connectError: String?
    /// Set while the host key dialog is shown.
    private(set) var hostKeyChallenge: HostKeyChallenge?

    @ObservationIgnored private var session: SSHSession?
    @ObservationIgnored private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored var onVisit: ((RemotePath) -> Void)?

    init(target: SessionTarget) {
        self.target = target
    }

    func start(env: AppEnvironment) async {
        guard session == nil else { return }
        connectError = nil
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
                fileSystem: SFTPFileSystem(session: session), cache: env.directoryCache,
                cacheID: target.connectionID, start: start)
            pane.onVisit = { [weak self] path in self?.onVisit?(path) }
            self.pane = pane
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
