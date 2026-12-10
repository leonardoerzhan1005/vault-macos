import Foundation
import Testing
import VaultModels
@testable import VaultCache

struct DirectoryCacheTests {
    let key = CacheKey(connectionID: UUID(), path: RemotePath("/var/www"))

    func items(_ names: String...) -> [RemoteItem] {
        names.map { RemoteItem(path: RemotePath("/var/www").appending($0), kind: .file) }
    }

    @Test func emitsFreshOnlyWhenEmpty() async throws {
        let cache = DirectoryCache(diskDirectory: nil)
        var updates: [ListingUpdate] = []
        for try await update in cache.listing(key, fetch: { items("a") }) { updates.append(update) }
        #expect(updates == [.fresh(items("a"))])
    }

    @Test func staleWhileRevalidate() async throws {
        let cache = DirectoryCache(diskDirectory: nil)
        let date = Date(timeIntervalSince1970: 1000)
        await cache.store(items("old"), for: key, at: date)
        var updates: [ListingUpdate] = []
        for try await update in cache.listing(key, fetch: { items("new") }) { updates.append(update) }
        #expect(updates == [.cached(items("old"), fetchedAt: date), .fresh(items("new"))])
        #expect(await cache.cached(key)?.items == items("new"))
    }

    @Test func fetchErrorAfterCachedValue() async {
        let cache = DirectoryCache(diskDirectory: nil)
        await cache.store(items("old"), for: key)
        var got: [ListingUpdate] = []
        do {
            for try await update in cache.listing(key, fetch: { throw VaultError.connectionLost }) { got.append(update) }
            Issue.record("expected an error")
        } catch {
            #expect(error as? VaultError == .connectionLost)
        }
        #expect(got.count == 1)
    }

    @Test func lruEviction() async {
        let cache = DirectoryCache(memoryLimit: 2, diskDirectory: nil)
        let id = UUID()
        let a = CacheKey(connectionID: id, path: RemotePath("/a"))
        let b = CacheKey(connectionID: id, path: RemotePath("/b"))
        let c = CacheKey(connectionID: id, path: RemotePath("/c"))
        await cache.store([], for: a)
        await cache.store([], for: b)
        _ = await cache.cached(a)           // a is now most recent
        await cache.store([], for: c)       // evicts b
        #expect(await cache.cached(a) != nil)
        #expect(await cache.cached(b) == nil)
        #expect(await cache.cached(c) != nil)
    }

    @Test func diskSnapshotSurvivesNewInstance() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "vault-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = DirectoryCache(diskDirectory: dir)
        await first.store(items("x", "y"), for: key)
        // Snapshot is written in the background.
        for _ in 0..<50 where (try? FileManager.default.contentsOfDirectory(atPath: dir.appending(path: key.connectionID.uuidString).path))?.isEmpty ?? true {
            try await Task.sleep(for: .milliseconds(20))
        }
        let second = DirectoryCache(diskDirectory: dir)
        #expect(await second.cached(key)?.items == items("x", "y"))
    }
}
