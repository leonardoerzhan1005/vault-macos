@preconcurrency import Citadel
import Foundation
import NIOCore
import VaultModels

/// `RemoteFileSystem` over SFTP, using the session's persistent navigation channel.
public final class SFTPFileSystem: RemoteFileSystem {
    public let session: SSHSession
    /// Requests kept in flight per file transfer (pipelining).
    public let pipelineDepth: Int
    /// Bytes per read/write request. OpenSSH accepts up to 255 KiB per read.
    public let chunkSize: Int

    public init(session: SSHSession, pipelineDepth: Int = 16, chunkSize: Int = 255 * 1024) {
        self.session = session
        self.pipelineDepth = max(1, pipelineDepth)
        self.chunkSize = chunkSize
    }

    // MARK: Listing

    public func list(_ path: RemotePath) async throws -> [RemoteItem] {
        let sftp = try await session.sftp()
        let names: [SFTPMessage.Name]
        do {
            names = try await sftp.listDirectory(atPath: path.string)
        } catch {
            throw SFTPErrorMapper.map(error, path: path.string)
        }
        var items: [RemoteItem] = []
        items.reserveCapacity(names.reduce(0) { $0 + $1.components.count })
        var symlinks: [Int] = []
        // A hostile or broken server could send "a/b" or "../x": such names would make
        // paths outside this folder (endless recursion, deleting a parent). Skip them.
        for component in names.flatMap(\.components) where Self.isPlainName(component.filename) {
            let item = Self.item(from: component, in: path)
            if item.kind == .symlink { symlinks.append(items.count) }
            items.append(item)
        }
        // READDIR reports links themselves; resolve what they point to (directories must be navigable).
        if !symlinks.isEmpty {
            let resolved = await resolveLinks(symlinks.map { items[$0].path }, sftp: sftp)
            for index in symlinks {
                let item = items[index]
                if let kind = resolved[item.path] {
                    items[index] = RemoteItem(
                        path: item.path, kind: .symlink, size: item.size, modified: item.modified,
                        permissions: item.permissions, owner: item.owner, group: item.group, linkTargetKind: kind)
                }
            }
        }
        return items
    }

    private func resolveLinks(_ paths: [RemotePath], sftp: SFTPClient) async -> [RemotePath: RemoteItemKind] {
        await withTaskGroup(of: (RemotePath, RemoteItemKind?).self) { group in
            var result: [RemotePath: RemoteItemKind] = [:]
            var iterator = paths.makeIterator()
            func addNext() {
                guard let path = iterator.next() else { return }
                group.addTask {
                    let attributes = try? await sftp.getAttributes(at: path.string)
                    return (path, attributes.map { Self.kind(fromMode: $0.permissions) })
                }
            }
            for _ in 0..<min(16, paths.count) { addNext() }
            while let next = await group.next() {
                if let kind = next.1 { result[next.0] = kind }
                addNext()
            }
            return result
        }
    }

    public func stat(_ path: RemotePath) async throws -> RemoteItem {
        let sftp = try await session.sftp()
        do {
            let attributes = try await sftp.getAttributes(at: path.string)
            return Self.item(path: path, attributes: attributes, longname: nil)
        } catch {
            throw SFTPErrorMapper.map(error, path: path.string)
        }
    }

    // MARK: Changes

    public func mkdir(_ path: RemotePath) async throws {
        try await perform(path) { try await $0.createDirectory(atPath: path.string) }
    }

    public func rename(_ from: RemotePath, to: RemotePath) async throws {
        try await perform(from) { try await $0.rename(at: from.string, to: to.string) }
    }

    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// The entry itself, without following a symlink. Citadel has no LSTAT request, so this
    /// reads the parent folder: READDIR reports links as links.
    func entry(_ path: RemotePath) async throws -> RemoteItem {
        if path.isRoot { return try await stat(path) }
        guard let item = try await list(path.parent).first(where: { $0.path == path }) else {
            throw VaultError.noSuchFile(path.string)
        }
        return item
    }

    public func delete(_ path: RemotePath, recursive: Bool) async throws {
        // STAT follows links, so a link to a folder looks like a folder: confirm with the
        // entry itself before emptying anything. A link (even a broken one) is just removed.
        if let followed = try? await stat(path), followed.kind == .directory, try await entry(path).kind == .directory {
            try await deleteDirectory(path, recursive: recursive)
        } else {
            try await perform(path) { try await $0.remove(at: path.string) }
        }
    }

    private func deleteDirectory(_ path: RemotePath, recursive: Bool) async throws {
        if recursive {
            for child in try await list(path) {
                if child.kind == .directory {
                    try await deleteDirectory(child.path, recursive: true)
                } else {
                    // Files and symlinks (to folders too) go as entries; links are never followed.
                    try await perform(child.path) { try await $0.remove(at: child.path.string) }
                }
            }
        }
        try await perform(path) { try await $0.rmdir(at: path.string) }
    }

    public func chmod(_ path: RemotePath, mode: FilePermissions) async throws {
        var newAttributes = SFTPFileAttributes()
        newAttributes.permissions = mode.rawValue
        let attributes = newAttributes
        try await perform(path) { try await $0.setAttributes(at: path.string, to: attributes) }
    }

    private func perform(_ path: RemotePath, _ body: @Sendable (SFTPClient) async throws -> Void) async throws {
        let sftp = try await session.sftp()
        do {
            try await body(sftp)
        } catch {
            throw SFTPErrorMapper.map(error, path: path.string)
        }
    }

    // MARK: Transfers (pipelined)

    public func download(
        _ path: RemotePath, to url: URL, offset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let sftp = try await session.openTransferChannel()
        defer { Task { try? await sftp.close() } }
        do {
            let file = UncheckedFile(try await sftp.openFile(filePath: path.string, flags: .read))
            defer { Task { try? await file.file.close() } }
            let size = Int64(try await file.file.readAttributes().size ?? 0)

            if offset == 0 || !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seek(toOffset: UInt64(offset))

            let chunk = Int64(chunkSize)
            var nextRequest = offset
            var nextWrite = offset
            // Ranges a short read left behind; requested before new ranges.
            var gaps: [(Int64, Int64)] = []
            var pending: [Int64: Data] = [:]
            try await withThrowingTaskGroup(of: (Int64, Int64, Data).self) { group in
                func enqueue() {
                    let range: (Int64, Int64)
                    if !gaps.isEmpty {
                        range = gaps.removeFirst()
                    } else if nextRequest < size {
                        range = (nextRequest, min(chunk, size - nextRequest))
                        nextRequest += range.1
                    } else {
                        return
                    }
                    let at = range.0, length = range.1
                    group.addTask {
                        var buffer = try await file.file.read(from: UInt64(at), length: UInt32(length))
                        let bytes = buffer.readBytes(length: buffer.readableBytes) ?? []
                        return (at, length, Data(bytes))
                    }
                }
                for _ in 0..<pipelineDepth { enqueue() }
                while let result = try await group.next() {
                    try Task.checkCancellation()
                    let (at, requested, data) = result
                    guard !data.isEmpty else { throw VaultError.remote("Unexpected end of file") }
                    if Int64(data.count) < requested {
                        gaps.append((at + Int64(data.count), requested - Int64(data.count)))
                    }
                    pending[at] = data
                    while let ready = pending.removeValue(forKey: nextWrite) {
                        try handle.write(contentsOf: ready)
                        nextWrite += Int64(ready.count)
                    }
                    progress(nextWrite)
                    enqueue()
                    if !gaps.isEmpty { enqueue() }
                }
            }
            if nextWrite < size { throw VaultError.connectionLost }
        } catch {
            throw SFTPErrorMapper.map(error, path: path.string)
        }
    }

    public func upload(
        _ url: URL, to path: RemotePath, offset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let sftp = try await session.openTransferChannel()
        defer { Task { try? await sftp.close() } }
        do {
            let flags: SFTPOpenFileFlags = offset == 0 ? [.write, .create, .truncate] : [.write]
            let file = UncheckedFile(try await sftp.openFile(filePath: path.string, flags: flags))
            defer { Task { try? await file.file.close() } }
            let reader = try FileHandle(forReadingFrom: url)
            defer { try? reader.close() }
            try reader.seek(toOffset: UInt64(offset))

            var position = offset
            var inFlight = 0
            var completed = offset
            try await withThrowingTaskGroup(of: Int64.self) { group in
                while true {
                    while inFlight < pipelineDepth, let data = try reader.read(upToCount: chunkSize), !data.isEmpty {
                        let at = position
                        position += Int64(data.count)
                        inFlight += 1
                        group.addTask {
                            try await file.file.write(ByteBuffer(bytes: data), at: UInt64(at))
                            return Int64(data.count)
                        }
                    }
                    guard let written = try await group.next() else { break }
                    try Task.checkCancellation()
                    inFlight -= 1
                    completed += written
                    progress(completed)
                }
            }
        } catch {
            throw SFTPErrorMapper.map(error, path: path.string)
        }
    }

    // MARK: Mapping

    static func item(from component: SFTPPathComponent, in directory: RemotePath) -> RemoteItem {
        item(path: directory.appending(component.filename), attributes: component.attributes, longname: component.longname)
    }

    static func item(path: RemotePath, attributes: SFTPFileAttributes, longname: String?) -> RemoteItem {
        let mode = attributes.permissions
        // `ls -l` style longname: "drwxr-xr-x 2 owner group 4096 Jan 1 00:00 name".
        let columns = longname?.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true) ?? []
        let owner = columns.count > 3 ? String(columns[2]) : attributes.uidgid.map { String($0.userId) }
        let group = columns.count > 3 ? String(columns[3]) : attributes.uidgid.map { String($0.groupId) }
        return RemoteItem(
            path: path,
            kind: kind(fromMode: mode),
            size: Int64(attributes.size ?? 0),
            modified: attributes.accessModificationTime?.modificationTime,
            permissions: mode.map { FilePermissions(rawValue: $0) },
            owner: owner,
            group: group)
    }

    static func kind(fromMode mode: UInt32?) -> RemoteItemKind {
        guard let mode else { return .other }
        switch mode & 0o170000 {
        case 0o040000: return .directory
        case 0o100000: return .file
        case 0o120000: return .symlink
        default: return .other
        }
    }
}

/// SFTPFile is not marked Sendable, but its requests go through the client's event loop and
/// are safe to issue concurrently; pipelining needs exactly that.
struct UncheckedFile: @unchecked Sendable {
    let file: SFTPFile
    init(_ file: SFTPFile) { self.file = file }
}
