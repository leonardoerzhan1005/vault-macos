import Darwin
import Foundation
import VaultModels

/// The Mac's own file system behind the same `RemoteFileSystem` protocol, so the local pane
/// reuses the remote pane's code. Uses lstat() directly: 10 000 entries list in a few ms.
public final class LocalFileSystem: RemoteFileSystem, @unchecked Sendable {
    private let ownerNames = NameCache()

    public init() {}

    public func list(_ path: RemotePath) async throws -> [RemoteItem] {
        try await Task.detached(priority: .userInitiated) { [ownerNames] in
            let fm = FileManager.default
            let names: [String]
            do {
                names = try fm.contentsOfDirectory(atPath: path.string)
            } catch {
                throw Self.map(error, path: path.string)
            }
            return names.compactMap { Self.item(at: path.appending($0), owners: ownerNames) }
        }.value
    }

    public func stat(_ path: RemotePath) async throws -> RemoteItem {
        guard let item = Self.item(at: path, owners: ownerNames) else {
            throw VaultError.noSuchFile(path.string)
        }
        return item
    }

    public func download(
        _ path: RemotePath, to url: URL, offset: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try copy(from: URL(fileURLWithPath: path.string), to: url, offset: offset, progress: progress)
    }

    public func upload(
        _ url: URL, to path: RemotePath, offset: Int64, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try copy(from: url, to: URL(fileURLWithPath: path.string), offset: offset, progress: progress)
    }

    public func mkdir(_ path: RemotePath) async throws {
        do {
            try FileManager.default.createDirectory(atPath: path.string, withIntermediateDirectories: false)
        } catch {
            throw Self.map(error, path: path.string)
        }
    }

    public func rename(_ from: RemotePath, to: RemotePath) async throws {
        guard !FileManager.default.fileExists(atPath: to.string) else { throw VaultError.alreadyExists(to.string) }
        do {
            try FileManager.default.moveItem(atPath: from.string, toPath: to.string)
        } catch {
            throw Self.map(error, path: from.string)
        }
    }

    /// Moves to the Trash only. Throws `TrashUnavailable` where there is no Trash (network
    /// volumes), so the caller can ask before deleting for good.
    public func trash(_ path: RemotePath) async throws {
        guard FileManager.default.fileExists(atPath: path.string) || (try? FileManager.default.destinationOfSymbolicLink(atPath: path.string)) != nil else {
            throw VaultError.noSuchFile(path.string)
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path.string), resultingItemURL: nil)
        } catch {
            throw TrashUnavailable(path: path.string)
        }
    }

    public func delete(_ path: RemotePath, recursive: Bool) async throws {
        let url = URL(fileURLWithPath: path.string)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.string, isDirectory: &isDirectory) else {
            throw VaultError.noSuchFile(path.string)
        }
        if isDirectory.boolValue, !recursive,
           let contents = try? FileManager.default.contentsOfDirectory(atPath: path.string), !contents.isEmpty {
            throw VaultError.remote("The folder is not empty.")
        }
        do {
            // Local deletes go to the Trash, like Finder.
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                throw Self.map(error, path: path.string)
            }
        }
    }

    public func chmod(_ path: RemotePath, mode: FilePermissions) async throws {
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: mode.rawValue)], ofItemAtPath: path.string)
        } catch {
            throw Self.map(error, path: path.string)
        }
    }

    public func setModificationDate(_ path: RemotePath, to date: Date) async throws {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path.string)
    }

    // MARK: Helpers

    private func copy(from source: URL, to destination: URL, offset: Int64, progress: @Sendable (Int64) -> Void) throws {
        do {
            if offset == 0 {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: source, to: destination)
                let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value
                progress(size ?? 0)
                return
            }
            let reader = try FileHandle(forReadingFrom: source)
            defer { try? reader.close() }
            let writer = try FileHandle(forWritingTo: destination)
            defer { try? writer.close() }
            try reader.seek(toOffset: UInt64(offset))
            try writer.truncate(atOffset: UInt64(offset))
            try writer.seek(toOffset: UInt64(offset))
            var written = offset
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try writer.write(contentsOf: chunk)
                written += Int64(chunk.count)
                progress(written)
            }
        } catch {
            throw Self.map(error, path: source.path)
        }
    }

    static func item(at path: RemotePath, owners: NameCache) -> RemoteItem? {
        var info = Darwin.stat()
        guard lstat(path.string, &info) == 0 else { return nil }
        let mode = UInt32(info.st_mode)
        let kind = kind(fromMode: mode)
        var linkTarget: RemoteItemKind?
        if kind == .symlink {
            var target = Darwin.stat()
            if fstatat(AT_FDCWD, path.string, &target, 0) == 0 { linkTarget = Self.kind(fromMode: UInt32(target.st_mode)) }
        }
        let modified = Date(
            timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        return RemoteItem(
            path: path,
            kind: kind,
            size: Int64(info.st_size),
            modified: modified,
            permissions: FilePermissions(rawValue: mode),
            owner: owners.user(info.st_uid),
            group: owners.group(info.st_gid),
            linkTargetKind: linkTarget)
    }

    static func kind(fromMode mode: UInt32) -> RemoteItemKind {
        switch mode & UInt32(S_IFMT) {
        case UInt32(S_IFDIR): .directory
        case UInt32(S_IFREG): .file
        case UInt32(S_IFLNK): .symlink
        default: .other
        }
    }

    static func map(_ error: Error, path: String) -> VaultError {
        let ns = error as NSError
        switch (ns.domain, ns.code) {
        case (NSCocoaErrorDomain, NSFileReadNoSuchFileError), (NSCocoaErrorDomain, NSFileNoSuchFileError):
            return .noSuchFile(path)
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError), (NSCocoaErrorDomain, NSFileWriteNoPermissionError):
            return .permissionDenied(path)
        case (NSCocoaErrorDomain, NSFileWriteFileExistsError):
            return .alreadyExists(path)
        case (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)):
            return .permissionDenied(path)
        default:
            return .remote(ns.localizedDescription)
        }
    }
}

/// uid/gid → name, cached (getpwuid is slow-ish and not thread-safe).
final class NameCache: @unchecked Sendable {
    private let lock = NSLock()
    private var users: [uid_t: String] = [:]
    private var groups: [gid_t: String] = [:]

    func user(_ uid: uid_t) -> String {
        lock.withLock {
            if let name = users[uid] { return name }
            let name = getpwuid(uid).flatMap { String(validatingCString: $0.pointee.pw_name) } ?? String(uid)
            users[uid] = name
            return name
        }
    }

    func group(_ gid: gid_t) -> String {
        lock.withLock {
            if let name = groups[gid] { return name }
            let name = getgrgid(gid).flatMap { String(validatingCString: $0.pointee.gr_name) } ?? String(gid)
            groups[gid] = name
            return name
        }
    }
}

/// The item could not be moved to the Trash (e.g. on a network volume).
public struct TrashUnavailable: LocalizedError, Sendable {
    public let path: String
    public var errorDescription: String? { "“\((path as NSString).lastPathComponent)” can’t be moved to the Trash." }
}
