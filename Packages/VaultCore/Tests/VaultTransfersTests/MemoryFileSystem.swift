import Foundation
import VaultModels

/// In-memory stand-in for a server. Can drop the "connection" once mid-upload.
final class MemoryFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (data: Data, modified: Date)] = [:]
    private var directories: Set<String> = ["/"]
    private var failNextUploadAfter: Int?
    private(set) var uploadOffsets: [Int64] = []
    var delay: Duration = .zero
    /// Called when the simulated connection drop happens (to change the source meanwhile).
    var onUploadFailure: (@Sendable () -> Void)?

    func put(_ path: String, _ text: String, modified: Date = Date()) {
        lock.withLock { files[path] = (Data(text.utf8), modified) }
    }

    func makeDirectory(_ path: String) { lock.withLock { _ = directories.insert(path) } }

    func text(_ path: String) -> String? {
        lock.withLock { files[path].map { String(decoding: $0.data, as: UTF8.self) } }
    }

    var allPaths: [String] { lock.withLock { (Array(files.keys) + Array(directories)).sorted() } }

    func failNextUpload(after bytes: Int) { lock.withLock { failNextUploadAfter = bytes } }

    var offsets: [Int64] { lock.withLock { uploadOffsets } }

    func list(_ path: RemotePath) async throws -> [RemoteItem] {
        try lock.withLock {
            guard directories.contains(path.string) else { throw VaultError.noSuchFile(path.string) }
            let dirs = directories.filter { $0 != "/" && RemotePath($0).parent == path }
                .map { RemoteItem(path: RemotePath($0), kind: .directory) }
            let fileItems = files.filter { RemotePath($0.key).parent == path }
                .map { RemoteItem(path: RemotePath($0.key), kind: .file, size: Int64($0.value.data.count), modified: $0.value.modified) }
            return dirs + fileItems
        }
    }

    func stat(_ path: RemotePath) async throws -> RemoteItem {
        try lock.withLock {
            if directories.contains(path.string) { return RemoteItem(path: path, kind: .directory) }
            if let file = files[path.string] {
                return RemoteItem(path: path, kind: .file, size: Int64(file.data.count), modified: file.modified)
            }
            throw VaultError.noSuchFile(path.string)
        }
    }

    func download(_ path: RemotePath, to url: URL, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if delay != .zero { try await Task.sleep(for: delay) }
        guard let data = lock.withLock({ files[path.string]?.data }) else { throw VaultError.noSuchFile(path.string) }
        if offset == 0 || !FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url)
        } else {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: data.dropFirst(Int(offset)))
        }
        progress(Int64(data.count))
    }

    func upload(_ url: URL, to path: RemotePath, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws {
        if delay != .zero { try await Task.sleep(for: delay) }
        let source = try Data(contentsOf: url)
        try lock.withLock {
            uploadOffsets.append(offset)
            guard directories.contains(path.parent.string) else { throw VaultError.noSuchFile(path.parent.string) }
            var data = offset > 0 ? (files[path.string]?.data.prefix(Int(offset)) ?? Data()) : Data()
            let remaining = source.dropFirst(Int(offset))
            if let limit = failNextUploadAfter {
                failNextUploadAfter = nil
                data.append(remaining.prefix(limit))
                files[path.string] = (data, Date())
                onUploadFailure?()
                throw VaultError.connectionLost
            }
            data.append(remaining)
            files[path.string] = (data, Date())
        }
        progress(Int64(source.count))
    }

    func mkdir(_ path: RemotePath) async throws {
        try lock.withLock {
            guard !directories.contains(path.string), files[path.string] == nil else { throw VaultError.alreadyExists(path.string) }
            guard directories.contains(path.parent.string) else { throw VaultError.noSuchFile(path.parent.string) }
            directories.insert(path.string)
        }
    }

    func rename(_ from: RemotePath, to: RemotePath) async throws {
        try lock.withLock {
            guard files[to.string] == nil, !directories.contains(to.string) else { throw VaultError.alreadyExists(to.string) }
            guard let file = files.removeValue(forKey: from.string) else { throw VaultError.noSuchFile(from.string) }
            files[to.string] = file
        }
    }

    func delete(_ path: RemotePath, recursive: Bool) async throws {
        lock.withLock {
            files[path.string] = nil
            directories.remove(path.string)
            if recursive {
                let prefix = path.string + "/"
                files = files.filter { !$0.key.hasPrefix(prefix) }
                directories = directories.filter { !$0.hasPrefix(prefix) }
            }
        }
    }

    func chmod(_ path: RemotePath, mode: FilePermissions) async throws {}
}
