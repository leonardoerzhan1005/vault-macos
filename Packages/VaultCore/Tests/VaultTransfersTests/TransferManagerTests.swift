import Foundation
import Testing
import VaultModels
@testable import VaultLocal
@testable import VaultTransfers

struct TransferManagerTests {
    let local = LocalFileSystem()

    func makeLocalTree() throws -> RemotePath {
        let url = FileManager.default.temporaryDirectory.appending(path: "vault-transfer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appending(path: "site/css"), withIntermediateDirectories: true)
        try Data("<html>".utf8).write(to: url.appending(path: "site/index.html"))
        try Data("body{}".utf8).write(to: url.appending(path: "site/css/app.css"))
        return RemotePath(url.resolvingSymlinksInPath().path)
    }

    func endpoints(_ remote: MemoryFileSystem) -> (TransferEndpoint, TransferEndpoint) {
        (TransferEndpoint(fileSystem: local, isLocal: true, label: "This Mac"),
         TransferEndpoint(fileSystem: remote, isLocal: false, label: "server"))
    }

    static let never: ConflictResolver = { _ in ConflictResolution(action: .skip) }

    @Test func uploadsAFolderRecursively() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let remote = MemoryFileSystem()
        remote.makeDirectory("/www")
        let (mac, server) = endpoints(remote)
        let manager = TransferManager()
        let item = try await local.stat(dir.appending("site"))
        let ids = await manager.enqueue(
            [TransferRequest(item: item, destination: RemotePath("/www/site"))],
            from: mac, to: server, owner: UUID(), resolver: Self.never)
        #expect(await manager.waitUntilFinished(ids[0]) == .completed)
        #expect(remote.text("/www/site/index.html") == "<html>")
        #expect(remote.text("/www/site/css/app.css") == "body{}")
        #expect(!remote.allPaths.contains { $0.hasSuffix(".vaultpart") })
        let snapshot = try #require(await manager.snapshots().first)
        #expect(snapshot.direction == .upload)
        #expect(snapshot.filesTotal == 2 && snapshot.filesDone == 2)
        #expect(snapshot.transferredBytes == 12 && snapshot.fraction == 1)
    }

    @Test func downloadsIntoALocalFolder() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let remote = MemoryFileSystem()
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        remote.put("/notes.txt", "remote notes", modified: modified)
        let (mac, server) = endpoints(remote)
        let manager = TransferManager()
        let item = try await remote.stat(RemotePath("/notes.txt"))
        let ids = await manager.enqueue(
            [TransferRequest(item: item, destination: dir.appending("notes.txt"))],
            from: server, to: mac, owner: UUID(), resolver: Self.never)
        #expect(await manager.waitUntilFinished(ids[0]) == .completed)
        let url = URL(fileURLWithPath: dir.appending("notes.txt").string)
        #expect(try String(contentsOf: url, encoding: .utf8) == "remote notes")
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(date == modified)
    }

    @Test func resumesAfterTheConnectionDrops() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let big = String(repeating: "0123456789", count: 1000)
        try Data(big.utf8).write(to: URL(fileURLWithPath: dir.appending("big.bin").string))
        let remote = MemoryFileSystem()
        remote.failNextUpload(after: 4000)
        let (mac, server) = endpoints(remote)
        let manager = TransferManager(retryBaseDelay: .milliseconds(10))
        let item = try await local.stat(dir.appending("big.bin"))
        let ids = await manager.enqueue(
            [TransferRequest(item: item, destination: RemotePath("/big.bin"))],
            from: mac, to: server, owner: UUID(), resolver: Self.never)
        #expect(await manager.waitUntilFinished(ids[0]) == .completed)
        #expect(remote.text("/big.bin") == big)
        #expect(remote.offsets == [0, 4000])
    }

    @Test func restartsInsteadOfResumingWhenTheSourceChanged() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let url = URL(fileURLWithPath: dir.appending("big.bin").string)
        try Data(String(repeating: "a", count: 10_000).utf8).write(to: url)
        let changed = String(repeating: "b", count: 12_000)
        let remote = MemoryFileSystem()
        remote.failNextUpload(after: 4000)
        remote.onUploadFailure = { try? Data(changed.utf8).write(to: url) }
        let (mac, server) = endpoints(remote)
        let manager = TransferManager(retryBaseDelay: .milliseconds(10))
        let item = try await local.stat(dir.appending("big.bin"))
        let ids = await manager.enqueue(
            [TransferRequest(item: item, destination: RemotePath("/big.bin"))],
            from: mac, to: server, owner: UUID(), resolver: Self.never)
        _ = await manager.waitUntilFinished(ids[0])
        // Never a mix of the old first 4000 bytes and the new rest.
        #expect(remote.offsets == [0, 0])
        #expect(remote.text("/big.bin") == changed)
        #expect(!remote.allPaths.contains { $0.hasSuffix(".vaultpart") })
    }

    @Test func conflictsAskOnceWhenApplyToAll() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let remote = MemoryFileSystem()
        remote.makeDirectory("/www")
        remote.makeDirectory("/www/site")
        remote.makeDirectory("/www/site/css")
        remote.put("/www/site/index.html", "old")
        remote.put("/www/site/css/app.css", "old")
        let (mac, server) = endpoints(remote)
        let asked = Counter()
        let manager = TransferManager()
        let item = try await local.stat(dir.appending("site"))
        let ids = await manager.enqueue(
            [TransferRequest(item: item, destination: RemotePath("/www/site"))],
            from: mac, to: server, owner: UUID(),
            resolver: { _ in asked.increment(); return ConflictResolution(action: .replace, applyToAll: true) })
        #expect(await manager.waitUntilFinished(ids[0]) == .completed)
        #expect(asked.value == 1)
        #expect(remote.text("/www/site/index.html") == "<html>")
        #expect(remote.text("/www/site/css/app.css") == "body{}")
    }

    @Test func skipAndKeepBoth() async throws {
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let remote = MemoryFileSystem()
        remote.put("/index.html", "old")
        let (mac, server) = endpoints(remote)
        let manager = TransferManager()
        let item = try await local.stat(dir.appending("site/index.html"))
        let request = [TransferRequest(item: item, destination: RemotePath("/index.html"))]

        let skipped = await manager.enqueue(request, from: mac, to: server, owner: UUID(), resolver: Self.never)
        #expect(await manager.waitUntilFinished(skipped[0]) == .skipped)
        #expect(remote.text("/index.html") == "old")

        let kept = await manager.enqueue(
            request, from: mac, to: server, owner: UUID(),
            resolver: { _ in ConflictResolution(action: .keepBoth) })
        #expect(await manager.waitUntilFinished(kept[0]) == .completed)
        #expect(remote.text("/index.html") == "old")
        #expect(remote.text("/index copy.html") == "<html>")
    }

    @Test func replaceIfNewerComparesDates() {
        let old = RemoteItem(path: RemotePath("/a"), kind: .file, modified: Date(timeIntervalSince1970: 100))
        let new = RemoteItem(path: RemotePath("/a"), kind: .file, modified: Date(timeIntervalSince1970: 200))
        let sameSecond = RemoteItem(path: RemotePath("/a"), kind: .file, modified: Date(timeIntervalSince1970: 100.4))
        #expect(TransferManager.resolve(.replaceIfNewer, source: new, existing: old) == .replace)
        #expect(TransferManager.resolve(.replaceIfNewer, source: old, existing: new) == .skip)
        #expect(TransferManager.resolve(.replaceIfNewer, source: sameSecond, existing: old) == .skip)
        #expect(TransferManager.resolve(.keepBoth, source: old, existing: new) == .keepBoth)
    }

    @Test func respectsConcurrencyAndCancelsQueuedJobs() async throws {
        let remote = MemoryFileSystem()
        remote.delay = .milliseconds(200)
        for index in 0..<3 { remote.put("/f\(index)", "data \(index)") }
        let dir = try makeLocalTree()
        defer { try? FileManager.default.removeItem(atPath: dir.string) }
        let (mac, server) = endpoints(remote)
        let manager = TransferManager(maxConcurrent: 1)
        var requests: [TransferRequest] = []
        for index in 0..<3 {
            requests.append(TransferRequest(item: try await remote.stat(RemotePath("/f\(index)")), destination: dir.appending("f\(index)")))
        }
        let ids = await manager.enqueue(requests, from: server, to: mac, owner: UUID(), resolver: Self.never)
        try await Task.sleep(for: .milliseconds(50))
        let statuses = await manager.snapshots().map(\.status)
        #expect(statuses.filter { $0 == .queued }.count == 2)
        await manager.cancel(ids[2])
        await manager.pause(ids[1])
        #expect(await manager.waitUntilFinished(ids[0]) == .completed)
        #expect(await manager.waitUntilFinished(ids[2]) == .cancelled)
        #expect(await manager.snapshots()[1].status == .paused)
        await manager.resume(ids[1])
        #expect(await manager.waitUntilFinished(ids[1]) == .completed)
        #expect(!FileManager.default.fileExists(atPath: dir.appending("f2").string))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
