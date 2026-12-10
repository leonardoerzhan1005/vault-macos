import Foundation
import Testing
import VaultModels
import VaultSecurity
@testable import VaultSFTP

/// Runs only with VAULT_IT=1 against IntegrationTests/docker-compose.yml (`make it`).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["VAULT_IT"] == "1"), .serialized)
struct SFTPIntegrationTests {
    static let endpoint = SSHEndpoint(host: "127.0.0.1", port: 2222, username: "vault")

    func makeSession(knownHosts: KnownHostsStore? = nil, password: String = "vault-test", approve: Bool = true) -> SSHSession {
        let store = knownHosts ?? KnownHostsStore(fileURL: FileManager.default.temporaryDirectory
            .appending(path: "it-known_hosts-\(UUID().uuidString)"))
        return SSHSession(
            endpoint: Self.endpoint, knownHosts: store,
            credential: { .password(password) },
            approveHostKey: { _ in approve })
    }

    @Test func connectListAndHostKeyIsRemembered() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "it-kh-\(UUID().uuidString)")
        let store = KnownHostsStore(fileURL: url)
        let session = makeSession(knownHosts: store)
        try await session.connect()
        let home = try await session.homeDirectory()
        let items = try await SFTPFileSystem(session: session).list(home)
        #expect(!home.isRoot)
        _ = items
        await session.close()

        // Second connection: the key is trusted, the approver must not be asked.
        let strict = SSHSession(
            endpoint: Self.endpoint, knownHosts: store, credential: { .password("vault-test") },
            approveHostKey: { _ in Issue.record("asked again"); return false })
        try await strict.connect()
        await strict.close()
    }

    @Test func rejectedHostKeyAndWrongPassword() async throws {
        await #expect(throws: VaultError.hostKeyRejected) {
            try await makeSession(approve: false).connect()
        }
        await #expect(throws: VaultError.authenticationRejected) {
            try await makeSession(password: "wrong").connect()
        }
    }

    @Test func fileOperationsAndPipelinedTransfers() async throws {
        let session = makeSession()
        let fs = SFTPFileSystem(session: session, pipelineDepth: 8, chunkSize: 64 * 1024)
        let home = try await session.homeDirectory()
        let dir = home.appending("vault-it-\(UUID().uuidString.prefix(8))")
        try await fs.mkdir(dir)

        // 3 MB of random-ish data, uploaded and downloaded with pipelining.
        let local = FileManager.default.temporaryDirectory.appending(path: "it-up-\(UUID().uuidString)")
        let payload = Data((0..<(3 * 1024 * 1024 + 123)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try payload.write(to: local)
        let remote = dir.appending("blob.bin")
        try await fs.upload(local, to: remote, offset: 0, progress: { _ in })
        #expect(try await fs.stat(remote).size == Int64(payload.count))

        let back = FileManager.default.temporaryDirectory.appending(path: "it-down-\(UUID().uuidString)")
        try await fs.download(remote, to: back, offset: 0, progress: { _ in })
        #expect(try Data(contentsOf: back) == payload)

        // Resume from the middle.
        try payload.prefix(1_000_000).write(to: back)
        try await fs.download(remote, to: back, offset: 1_000_000, progress: { _ in })
        #expect(try Data(contentsOf: back) == payload)

        try await fs.chmod(remote, mode: FilePermissions(rawValue: 0o600))
        #expect(try await fs.stat(remote).permissions?.octal == "600")

        let renamed = dir.appending("renamed.bin")
        try await fs.rename(remote, to: renamed)
        try await fs.mkdir(dir.appending("sub"))
        let names = try await fs.list(dir).map(\.name).sorted()
        #expect(names == ["renamed.bin", "sub"])

        await #expect(throws: VaultError.noSuchFile(remote.string)) { try await fs.stat(remote) }
        try await fs.delete(dir, recursive: true)
        await #expect(throws: (any Error).self) { try await fs.list(dir) }
        await session.close()
    }
}
