import Foundation

/// Abstraction over a remote file system. SFTP today; FTP/FTPS, S3, WebDAV later.
/// Implementations must be safe to call from any task.
public protocol RemoteFileSystem: Sendable {
    func list(_ path: RemotePath) async throws -> [RemoteItem]
    func stat(_ path: RemotePath) async throws -> RemoteItem
    func download(
        _ path: RemotePath, to url: URL, offset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws
    func upload(
        _ url: URL, to path: RemotePath, offset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws
    func mkdir(_ path: RemotePath) async throws
    func rename(_ from: RemotePath, to: RemotePath) async throws
    func delete(_ path: RemotePath, recursive: Bool) async throws
    func chmod(_ path: RemotePath, mode: FilePermissions) async throws
    /// Sets the modification date after a transfer, so "replace if newer" stays meaningful.
    func setModificationDate(_ path: RemotePath, to date: Date) async throws
}

extension RemoteFileSystem {
    /// Default: not supported, silently ignored.
    public func setModificationDate(_ path: RemotePath, to date: Date) async throws {}
}
