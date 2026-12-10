import Foundation
import Testing
import VaultModels
import VaultSecurity
@testable import VaultSFTP
import VaultLocal
import VaultTransfers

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

    /// Whole folders through the transfer queue against a real server, both directions,
    /// and a second upload that hits conflicts ("replace" for all).
    @Test func transferQueueRoundTrip() async throws {
        let session = makeSession()
        try await session.connect()
        defer { Task { await session.close() } }
        let remoteFS = SFTPFileSystem(session: session)
        let home = try await session.homeDirectory()

        let root = FileManager.default.temporaryDirectory.appending(path: "it-tq-\(UUID().uuidString)")
        let site = root.appending(path: "site")
        try FileManager.default.createDirectory(at: site.appending(path: "assets"), withIntermediateDirectories: true)
        let big = Data((0..<(2 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        try big.write(to: site.appending(path: "assets/big.bin"))
        try Data("<h1>hi</h1>".utf8).write(to: site.appending(path: "index.html"))
        defer { try? FileManager.default.removeItem(at: root) }

        let local = LocalFileSystem()
        let mac = TransferEndpoint(fileSystem: local, isLocal: true, label: "Mac")
        let server = TransferEndpoint(fileSystem: remoteFS, isLocal: false, label: "it")
        let manager = TransferManager()
        let item = try await local.stat(RemotePath(site.resolvingSymlinksInPath().path))
        let target = home.appending("vault-tq-\(UUID().uuidString.prefix(8))")

        let up = await manager.enqueue([TransferRequest(item: item, destination: target)], from: mac, to: server,
                                       owner: UUID(), resolver: { _ in ConflictResolution(action: .skip) })
        #expect(await manager.waitUntilFinished(up[0]) == .completed)
        #expect(try await remoteFS.stat(target.appending("assets").appending("big.bin")).size == Int64(big.count))

        let again = await manager.enqueue([TransferRequest(item: item, destination: target)], from: mac, to: server,
                                          owner: UUID(), resolver: { _ in ConflictResolution(action: .replace, applyToAll: true) })
        #expect(await manager.waitUntilFinished(again[0]) == .completed)

        let back = root.appending(path: "back")
        let remoteItem = try await remoteFS.stat(target)
        let down = await manager.enqueue([TransferRequest(item: remoteItem, destination: RemotePath(back.path))], from: server, to: mac,
                                         owner: UUID(), resolver: { _ in ConflictResolution(action: .skip) })
        #expect(await manager.waitUntilFinished(down[0]) == .completed)
        #expect(try Data(contentsOf: back.appending(path: "assets/big.bin")) == big)
        #expect(try String(contentsOf: back.appending(path: "index.html"), encoding: .utf8) == "<h1>hi</h1>")
        try await remoteFS.delete(target, recursive: true)
    }

    /// Deleting must remove links as links: never the folder a link points to.
    @Test func deleteNeverFollowsSymlinks() async throws {
        let session = makeSession()
        try await session.connect()
        let fs = SFTPFileSystem(session: session)
        let home = try await session.homeDirectory()
        let dir = home.appending("vault-links-\(UUID().uuidString.prefix(8))")
        let d = dir.string
        _ = try await session.runForTesting(
            "mkdir -p '\(d)/target' '\(d)/tree' && echo keep > '\(d)/target/keep.txt' && ln -s target '\(d)/link' "
                + "&& ln -s /nonexistent '\(d)/broken' && ln -s ../target '\(d)/tree/inner'")
        let keep = dir.appending("target").appending("keep.txt")

        try await fs.delete(dir.appending("link"), recursive: true)
        #expect(try await fs.stat(keep).size == 5)
        await #expect(throws: (any Error).self) { try await fs.entry(dir.appending("link")) }

        try await fs.delete(dir.appending("broken"), recursive: false)
        await #expect(throws: (any Error).self) { try await fs.entry(dir.appending("broken")) }

        try await fs.delete(dir.appending("tree"), recursive: true)
        #expect(try await fs.stat(keep).size == 5)

        try await fs.delete(dir, recursive: true)
        await #expect(throws: (any Error).self) { try await fs.stat(dir) }
        await session.close()
    }
}
