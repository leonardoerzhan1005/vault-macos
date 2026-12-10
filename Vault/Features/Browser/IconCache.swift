import AppKit
import UniformTypeIdentifiers
import VaultModels

/// File icons by extension. `NSWorkspace.icon(for:)` is slow enough to matter at 10 000 rows,
/// so each type is resolved once.
@MainActor
final class IconCache {
    static let shared = IconCache()

    private var byExtension: [String: NSImage] = [:]
    private lazy var folder = NSWorkspace.shared.icon(for: .folder)
    private lazy var genericFile = NSWorkspace.shared.icon(for: .data)
    private lazy var symlink = NSWorkspace.shared.icon(for: .aliasFile)

    func icon(for item: RemoteItem) -> NSImage {
        if item.isDirectoryLike { return folder }
        if item.kind == .symlink { return symlink }
        let ext = (item.name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return genericFile }
        if let cached = byExtension[ext] { return cached }
        let image = UTType(filenameExtension: ext).map { NSWorkspace.shared.icon(for: $0) } ?? genericFile
        byExtension[ext] = image
        return image
    }
}
