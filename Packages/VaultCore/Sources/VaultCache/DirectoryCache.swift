import CryptoKit
import Foundation
import VaultModels

public struct CacheKey: Hashable, Sendable {
    public let connectionID: UUID
    public let path: RemotePath

    public init(connectionID: UUID, path: RemotePath) {
        self.connectionID = connectionID
        self.path = path
    }
}

public enum ListingUpdate: Sendable, Equatable {
    /// From memory or disk; shown immediately while the server is asked.
    case cached([RemoteItem], fetchedAt: Date)
    /// Fresh from the server.
    case fresh([RemoteItem])
}

/// Stale-while-revalidate cache of directory listings: memory LRU + binary snapshots on disk
/// (Caches/Listings), so even the first visit after relaunch is instant.
public actor DirectoryCache {
    private struct Entry {
        var items: [RemoteItem]
        var fetchedAt: Date
        var lastUsed: UInt64
    }

    private var memory: [CacheKey: Entry] = [:]
    private var clock: UInt64 = 0
    private let memoryLimit: Int
    private let diskDirectory: URL?

    /// `diskDirectory = nil` disables disk snapshots (tests).
    public init(memoryLimit: Int = 256, diskDirectory: URL? = DirectoryCache.defaultDiskDirectory) {
        self.memoryLimit = memoryLimit
        self.diskDirectory = diskDirectory
    }

    public static var defaultDiskDirectory: URL {
        URL.cachesDirectory.appending(path: "Listings", directoryHint: .isDirectory)
    }

    public func cached(_ key: CacheKey) -> (items: [RemoteItem], fetchedAt: Date)? {
        clock += 1
        if var entry = memory[key] {
            entry.lastUsed = clock
            memory[key] = entry
            return (entry.items, entry.fetchedAt)
        }
        guard let snapshot = readSnapshot(key) else { return nil }
        memory[key] = Entry(items: snapshot.items, fetchedAt: snapshot.fetchedAt, lastUsed: clock)
        trim()
        return (snapshot.items, snapshot.fetchedAt)
    }

    public func store(_ items: [RemoteItem], for key: CacheKey, at date: Date = .now) {
        clock += 1
        memory[key] = Entry(items: items, fetchedAt: date, lastUsed: clock)
        trim()
        writeSnapshot(Snapshot(items: items, fetchedAt: date), for: key)
    }

    public func invalidate(_ key: CacheKey) {
        memory[key] = nil
        if let url = snapshotURL(key) { try? FileManager.default.removeItem(at: url) }
    }

    public func invalidateAll(connectionID: UUID) {
        memory = memory.filter { $0.key.connectionID != connectionID }
        if let dir = diskDirectory?.appending(path: connectionID.uuidString, directoryHint: .isDirectory) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Emits the cached listing (if any) at once, then the fresh one from `fetch`.
    /// If the fetch fails after a cached value was shown, the error is still thrown so the UI can say so.
    public nonisolated func listing(
        _ key: CacheKey,
        fetch: @escaping @Sendable () async throws -> [RemoteItem]
    ) -> AsyncThrowingStream<ListingUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                if let hit = await self.cached(key) {
                    continuation.yield(.cached(hit.items, fetchedAt: hit.fetchedAt))
                }
                do {
                    let fresh = try await fetch()
                    await self.store(fresh, for: key)
                    continuation.yield(.fresh(fresh))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Memory

    private func trim() {
        guard memory.count > memoryLimit else { return }
        let overflow = memory.count - memoryLimit
        for key in memory.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }).prefix(overflow).map(\.key) {
            memory[key] = nil
        }
    }

    // MARK: Disk

    private struct Snapshot: Codable, Sendable {
        var items: [RemoteItem]
        var fetchedAt: Date
    }

    private func snapshotURL(_ key: CacheKey) -> URL? {
        guard let diskDirectory else { return nil }
        let digest = SHA256.hash(data: Data(key.path.string.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return diskDirectory
            .appending(path: key.connectionID.uuidString, directoryHint: .isDirectory)
            .appending(path: digest + ".plist")
    }

    private func readSnapshot(_ key: CacheKey) -> Snapshot? {
        guard let url = snapshotURL(key), let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(Snapshot.self, from: data)
    }

    private func writeSnapshot(_ snapshot: Snapshot, for key: CacheKey) {
        guard let url = snapshotURL(key) else { return }
        // Encoding 10 000 items takes a few ms; do it off the actor.
        Task.detached(priority: .utility) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(snapshot) else { return }
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
