import Darwin
import Foundation
import VaultModels
import VaultSecurity

/// What the agent can offer and sign. The app implements it on top of KeyStore.
public protocol AgentKeyProvider: Sendable {
    func identities() async -> [SSHPublicKey]
    /// Returns an SSH signature blob, or throws to answer SSH_AGENT_FAILURE.
    func sign(keyBlob: Data, data: Data, flags: UInt32) async throws -> Data
}

/// ssh-agent on a Unix socket. Point ssh at it with `IdentityAgent <socket path>`.
///
/// Each client gets its own thread with blocking reads: connections are few and short,
/// and a signature can wait for Touch ID without tying up the concurrency pool.
/// Only processes of the same user may connect (socket mode 0600 plus a peer uid check).
public final class SSHAgentServer: @unchecked Sendable {
    public let socketPath: String
    private let provider: any AgentKeyProvider
    private let queue = DispatchQueue(label: "dev.vault.agent")
    private let lock = NSLock()
    private var acceptSource: DispatchSourceRead?

    public init(socketPath: String, provider: any AgentKeyProvider) {
        self.socketPath = socketPath
        self.provider = provider
    }

    public var isRunning: Bool { lock.withLock { acceptSource != nil } }

    public func start() throws {
        guard !isRunning else { return }
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw VaultError.remote("The agent socket path is too long.")
        }
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.posixError("socket") }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: socketPath.utf8)
            buffer[socketPath.utf8.count] = 0
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw Self.posixError("bind")
        }
        chmod(socketPath, 0o600)
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw Self.posixError("listen")
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClients(fd) }
        source.setCancelHandler { close(fd) }
        lock.withLock { acceptSource = source }
        source.resume()
        Log.keys.info("SSH agent listening")
    }

    public func stop() {
        let source = lock.withLock { () -> DispatchSourceRead? in
            defer { acceptSource = nil }
            return acceptSource
        }
        source?.cancel()
        unlink(socketPath)
    }

    deinit { stop() }

    // MARK: Clients

    private func acceptClients(_ listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                close(client)
                continue
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let thread = Thread { [self] in serve(client) }
            thread.name = "dev.vault.agent.client"
            thread.start()
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        while true {
            guard let header = Self.read(client, count: 4) else { return }
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length <= AgentCodec.maxMessageLength,
                  let payload = Self.read(client, count: length) else { return }
            let reply = respond(to: Data(payload))
            guard Self.write(client, reply) else { return }
        }
    }

    private func respond(to payload: Data) -> Data {
        guard let request = try? AgentCodec.parse(payload) else { return AgentCodec.failureMessage }
        let provider = provider
        switch request {
        case .requestIdentities:
            return Self.wait { AgentCodec.identities(await provider.identities()) }
        case .sign(let blob, let data, let flags):
            return Self.wait {
                do {
                    return AgentCodec.signature(try await provider.sign(keyBlob: blob, data: data, flags: flags))
                } catch {
                    Log.keys.info("Agent signature refused: \(error.localizedDescription, privacy: .public)")
                    return AgentCodec.failureMessage
                }
            }
        case .unsupported:
            return AgentCodec.failureMessage
        }
    }

    /// Runs async work from a client thread (never from the concurrency pool).
    private static func wait(_ work: @escaping @Sendable () async -> Data) -> Data {
        let box = DataBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            box.value = await work()
            semaphore.signal()
        }
        semaphore.wait()
        return box.value
    }

    private static func read(_ fd: Int32, count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + offset, count - offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return nil }
            offset += n
        }
        return buffer
    }

    private static func write(_ fd: Int32, _ data: Data) -> Bool {
        let bytes = [UInt8](data)
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return false }
            offset += n
        }
        return true
    }

    private static func posixError(_ call: String) -> VaultError {
        VaultError.remote("Could not start the SSH agent (\(call): \(String(cString: strerror(errno)))).")
    }
}

private final class DataBox: @unchecked Sendable {
    var value = Data()
}
