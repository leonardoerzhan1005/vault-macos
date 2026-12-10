import CryptoKit
import Foundation
import VaultModels

/// Local copies of remote files for Quick Look and "Open". A copy is reused while the
/// server still reports the same size and modification date.
enum PreviewCache {
    static let maxBytes: Int64 = 512 * 1024 * 1024

    static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Previews", directoryHint: .isDirectory)
    }

    static func localCopy(of item: RemoteItem, from fs: any RemoteFileSystem, connection: UUID) async throws -> URL {
        guard item.size <= maxBytes else {
            let size = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
            throw VaultError.remote("“\(item.name)” is \(size), too large to preview. Download it instead.")
        }
        let key = SHA256.hash(data: Data("\(connection.uuidString)\n\(item.path.string)".utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        let folder = root.appending(path: key, directoryHint: .isDirectory)
        let url = folder.appending(path: item.name)
        let fm = FileManager.default
        if let attributes = try? fm.attributesOfItem(atPath: url.path),
           (attributes[.size] as? NSNumber)?.int64Value == item.size,
           let date = attributes[.modificationDate] as? Date, let modified = item.modified,
           abs(date.timeIntervalSince(modified)) < 1 {
            return url
        }
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appending(path: ".download")
        try await fs.download(item.path, to: part, offset: 0, progress: { _ in })
        try fm.moveItem(at: part, to: url)
        if let modified = item.modified {
            try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    /// Removes copies older than `maxAge` (3 days). Runs in the background at launch.
    static func prune(maxAge: TimeInterval = 3 * 86_400) {
        let folderRoot = Self.root
        Task.detached(priority: .background) {
            let fm = FileManager.default
            let cutoff = Date().addingTimeInterval(-maxAge)
            let folders = (try? fm.contentsOfDirectory(at: folderRoot, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for folder in folders {
                let date = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if date < cutoff { try? fm.removeItem(at: folder) }
            }
        }
    }
}
