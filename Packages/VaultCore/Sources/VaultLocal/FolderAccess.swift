import Foundation
import VaultModels

/// Sandbox access to local folders. The app may read ~/Downloads (entitlement) and any folder
/// the user picked in an open panel; picks are remembered as security-scoped bookmarks.
@MainActor
public final class FolderAccess {
    public static let shared = FolderAccess()
    private let defaultsKey = "grantedFolderBookmarks"
    private var active: [URL] = []

    public init() {
        restore()
    }

    /// Folders the app can browse, most recent first.
    public private(set) var roots: [URL] = []

    public var downloads: URL {
        // Inside the sandbox this resolves to the real ~/Downloads thanks to the entitlement.
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Downloads")
    }

    public func canAccess(_ path: RemotePath) -> Bool {
        let candidates = [downloads] + roots
        return candidates.contains { root in
            let rootPath = root.standardizedFileURL.path
            return path.string == rootPath || path.string.hasPrefix(rootPath + "/")
        }
    }

    /// Call with a URL from NSOpenPanel / fileImporter.
    public func grant(_ url: URL) {
        guard let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return
        }
        var stored = UserDefaults.standard.array(forKey: defaultsKey) as? [Data] ?? []
        stored.insert(data, at: 0)
        UserDefaults.standard.set(Array(stored.prefix(20)), forKey: defaultsKey)
        if url.startAccessingSecurityScopedResource() { active.append(url) }
        roots.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        roots.insert(url, at: 0)
    }

    private func restore() {
        let stored = UserDefaults.standard.array(forKey: defaultsKey) as? [Data] ?? []
        var fresh: [Data] = []
        for data in stored {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale) else {
                continue
            }
            if url.startAccessingSecurityScopedResource() {
                active.append(url)
                roots.append(url)
                fresh.append(stale ? ((try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)) ?? data) : data)
            }
        }
        UserDefaults.standard.set(fresh, forKey: defaultsKey)
    }
}
