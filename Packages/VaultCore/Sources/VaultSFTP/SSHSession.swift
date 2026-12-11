@preconcurrency import Citadel
import CryptoKit
import Foundation
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import VaultModels
import VaultSecurity

/// One persistent SSH connection per server window. Keeps a navigation SFTP channel open,
/// sends keep-alives and reconnects with backoff without the UI losing its state.
public actor SSHSession {
    public let endpoint: SSHEndpoint
    private let credentialProvider: @Sendable () async throws -> SSHCredential
    private let knownHosts: KnownHostsStore
    private let approveHostKey: HostKeyApprover

    private var credential: SSHCredential?
    private var client: SSHClient?
    private var navigation: SFTPClient?
    private var connectTask: Task<Void, Error>?
    private var keepAliveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pendingClose: SSHClient?
    private var isClosed = false
    private(set) public var state: SessionState = .idle {
        didSet { if state != oldValue { stateContinuation.yield(state) } }
    }

    public nonisolated let states: AsyncStream<SessionState>
    private let stateContinuation: AsyncStream<SessionState>.Continuation

    public static let keepAliveInterval: Duration = .seconds(15)
    static let reconnectDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(30)]

    public init(
        endpoint: SSHEndpoint,
        knownHosts: KnownHostsStore,
        credential: @escaping @Sendable () async throws -> SSHCredential,
        approveHostKey: @escaping HostKeyApprover
    ) {
        self.endpoint = endpoint
        self.knownHosts = knownHosts
        self.credentialProvider = credential
        self.approveHostKey = approveHostKey
        let (stream, continuation) = AsyncStream.makeStream(of: SessionState.self, bufferingPolicy: .bufferingNewest(8))
        states = stream
        stateContinuation = continuation
    }

    // MARK: Public API

    /// Connects if needed. Concurrent callers share one attempt.
    /// A closed session stays closed: open a new SSHSession instead (it would otherwise
    /// come back to life with nobody holding it).
    public func connect() async throws {
        guard !isClosed else { throw VaultError.notConnected }
        if client?.isConnected == true, navigation?.isActive == true { return }
        if let connectTask { return try await connectTask.value }
        // A reconnect is already under way: let it finish instead of racing it.
        if let reconnectTask {
            await reconnectTask.value
            guard !isClosed else { throw VaultError.notConnected }
            if client?.isConnected == true, navigation?.isActive == true { return }
            // Another caller may have started connecting while we waited.
            if let connectTask { return try await connectTask.value }
        }
        state = .connecting
        let task = Task { try await self.establish() }
        connectTask = task
        defer { if connectTask == task { connectTask = nil } }
        do {
            try await task.value
            guard !isClosed else { throw VaultError.notConnected }
            state = .connected
            startKeepAlive()
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    /// The navigation SFTP channel, reconnecting first if the connection dropped.
    public func sftp() async throws -> SFTPClient {
        if let navigation, navigation.isActive, client?.isConnected == true { return navigation }
        if isClosed { throw VaultError.notConnected }
        try await connect()
        guard let navigation else { throw VaultError.notConnected }
        return navigation
    }

    /// A separate SFTP channel on the same connection, for transfers (stage 4).
    public func openTransferChannel() async throws -> SFTPClient {
        _ = try await sftp()
        guard let client else { throw VaultError.notConnected }
        return try await client.openSFTP()
    }

    /// Runs one command and returns its output. The app only passes the fixed, read-only
    /// `AuditScript.command` (Server Audit); integration tests use it for fixtures.
    @_spi(Audit) public func execute(_ command: String, maxBytes: Int = 16 * 1024 * 1024) async throws -> String {
        _ = try await sftp()
        guard let client else { throw VaultError.notConnected }
        let buffer = try await client.executeCommand(command, maxResponseSize: maxBytes)
        return buffer.getString(at: buffer.readerIndex, length: buffer.readableBytes) ?? ""
    }

    func runForTesting(_ command: String) async throws -> String {
        try await execute(command)
    }

    public func homeDirectory() async throws -> RemotePath {
        let sftp = try await self.sftp()
        do {
            return RemotePath(try await sftp.getRealPath(atPath: "."))
        } catch {
            throw SFTPErrorMapper.map(error, path: ".")
        }
    }

    public func close() async {
        isClosed = true
        keepAliveTask?.cancel()
        reconnectTask?.cancel()
        connectTask?.cancel()
        let oldNavigation = navigation, oldClient = client
        navigation = nil
        client = nil
        try? await oldNavigation?.close()
        try? await oldClient?.close()
        state = .disconnected
    }

    // MARK: Connecting

    private func establish() async throws {
        if credential == nil { credential = try await credentialProvider() }
        guard let credential else { throw VaultError.notConnected }

        let auth = try Self.authenticationMethod(for: credential, username: endpoint.username)
        let hostKeyDelegate = HostKeyDelegate(
            host: endpoint.host, port: endpoint.port, knownHosts: knownHosts, approve: approveHostKey)
        let newClient: SSHClient
        do {
            newClient = try await SSHClient.connect(
                host: endpoint.host,
                port: endpoint.port,
                authenticationMethod: auth,
                hostKeyValidator: .custom(hostKeyDelegate),
                reconnect: .never,
                connectTimeout: .seconds(15))
        } catch {
            throw ConnectErrorMapper.map(error, host: endpoint.host, hostKeyOutcome: hostKeyDelegate.outcome)
        }
        // Closed while connecting (window closed during a host-key question): drop it.
        if isClosed {
            try? await newClient.close()
            throw VaultError.notConnected
        }
        let newNavigation: SFTPClient
        do {
            newNavigation = try await newClient.openSFTP()
        } catch {
            try? await newClient.close()
            throw SFTPErrorMapper.map(error, path: "/")
        }
        if isClosed {
            try? await newNavigation.close()
            try? await newClient.close()
            throw VaultError.notConnected
        }
        let identity = ObjectIdentifier(newClient)
        newClient.onDisconnect { [weak self] in
            // Only the current client may trigger a reconnect; a replaced one closing later must not.
            Task { await self?.connectionDropped(from: identity) }
        }
        // Another attempt won meanwhile: keep it, close ours. (No await between check and swap.)
        if client?.isConnected == true, navigation?.isActive == true {
            try? await newNavigation.close()
            try? await newClient.close()
        } else {
            client = newClient
            navigation = newNavigation
        }
        Log.network.info("Connected to \(self.endpoint.displayName, privacy: .private)")
    }

    static func authenticationMethod(for credential: SSHCredential, username: String) throws -> SSHAuthenticationMethod {
        switch credential {
        case .password(let password):
            return .custom(CredentialAuthDelegate(username: username, password: password))
        case .privateKey(let material):
            if case .rsa(let parts) = material {
                // Citadel's own RSA method negotiates the signature algorithm.
                let key = try Insecure.RSA.PrivateKey(sshRsa: OpenSSHKeyWriter.unencryptedRSAFile(parts))
                return .rsa(username: username, privateKey: key)
            }
            return .custom(CredentialAuthDelegate(username: username, key: try nioKey(material)))
        case .privateKeys(let materials):
            guard !materials.isEmpty else {
                throw VaultError.remote("The vault has no SSH keys. Import or create one in SSH Keys.")
            }
            return .custom(CredentialAuthDelegate(username: username, keys: try materials.map(nioKey)))
        }
    }

    static func nioKey(_ material: SSHPrivateKeyMaterial) throws -> NIOSSHPrivateKey {
        switch material {
        case .ed25519(let seed):
            return NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: seed))
        case .ecdsa(.p256, let scalar):
            return NIOSSHPrivateKey(p256Key: try P256.Signing.PrivateKey(rawRepresentation: scalar))
        case .ecdsa(.p384, let scalar):
            return NIOSSHPrivateKey(p384Key: try P384.Signing.PrivateKey(rawRepresentation: scalar))
        case .ecdsa(.p521, let scalar):
            return NIOSSHPrivateKey(p521Key: try P521.Signing.PrivateKey(rawRepresentation: scalar))
        case .rsa(let parts):
            return NIOSSHPrivateKey(custom: try Insecure.RSA.PrivateKey(sshRsa: OpenSSHKeyWriter.unencryptedRSAFile(parts)))
        case .secureEnclaveP256(let handle):
            return NIOSSHPrivateKey(secureEnclaveP256Key: try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: handle))
        }
    }

    // MARK: Keep-alive and reconnect

    private func startKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: SSHSession.keepAliveInterval)
                guard !Task.isCancelled, let self else { return }
                await self.ping()
            }
        }
    }

    private func ping() async {
        guard state == .connected, let navigation else { return }
        let alive = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await navigation.getRealPath(atPath: ".")) != nil }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !alive { await connectionDropped() }
    }

    /// `from` is the client that reported the drop (nil: the keep-alive noticed it).
    private func connectionDropped(from identity: ObjectIdentifier? = nil) async {
        guard !isClosed, reconnectTask == nil, state != .connecting else { return }
        if let identity, client.map({ ObjectIdentifier($0) }) != identity { return }
        Log.network.info("Connection dropped; reconnecting")
        keepAliveTask?.cancel()
        pendingClose = client
        client = nil
        navigation = nil
        // Claim the reconnect before any await, so a second drop report can't start
        // another loop while the old client is closing.
        reconnectTask = Task { [weak self] in
            await self?.closeDroppedThenReconnect()
        }
    }

    /// The dropped client stays in actor state until closed (it isn't Sendable).
    private func closeDroppedThenReconnect() async {
        let old = pendingClose
        pendingClose = nil
        try? await old?.close()
        await reconnectLoop()
    }

    private func reconnectLoop() async {
        defer { reconnectTask = nil }
        for (index, delay) in Self.reconnectDelays.enumerated() {
            guard !isClosed, !Task.isCancelled else { return }
            state = .reconnecting(attempt: index + 1)
            try? await Task.sleep(for: delay)
            do {
                try await establish()
                guard !isClosed else { return }
                state = .connected
                startKeepAlive()
                return
            } catch let error as VaultError where error == .authenticationRejected || error == .hostKeyRejected {
                state = .failed(error.localizedDescription)
                return
            } catch {
                continue
            }
        }
        state = .failed(VaultError.connectionLost.localizedDescription)
    }
}
