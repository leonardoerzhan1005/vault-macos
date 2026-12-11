import Foundation
import Observation
import VaultCache
import VaultLocal
import VaultModels
import VaultTransfers

enum PaneKind: Equatable {
    case local
    case remote
}

/// State and operations of one file pane (local or remote): path, history, listing,
/// sorting, filter, and file operations.
@MainActor
@Observable
final class FilePaneModel {
    let id = UUID()
    let kind: PaneKind
    /// "This Mac" or the server name; shown in transfers.
    let label: String
    let fileSystem: any RemoteFileSystem
    let cache: DirectoryCache
    let cacheID: UUID

    private(set) var path: RemotePath
    private(set) var allItems: [RemoteItem] = []
    private(set) var visibleItems: [RemoteItem] = []
    private(set) var isLoading = false
    /// True while showing a cached listing that the server has not confirmed yet.
    private(set) var isStale = false
    private(set) var errorMessage: String?
    private(set) var history = BrowserHistory()
    /// Number of file operations running (spinner in the status bar).
    private(set) var busyOperations = 0

    var selection: Set<RemotePath> = []
    var renamingPath: RemotePath?
    var sort = FileSort() { didSet { if sort != oldValue { recompute() } } }
    var filter = "" { didSet { if filter != oldValue { recompute() } } }
    var showHidden = false { didSet { if showHidden != oldValue { recompute() } } }

    /// Called after every successful navigation (recent folders, window restoration).
    @ObservationIgnored var onVisit: ((RemotePath) -> Void)?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var recomputeGeneration = 0

    init(kind: PaneKind, label: String, fileSystem: any RemoteFileSystem, cache: DirectoryCache, cacheID: UUID, start: RemotePath) {
        self.kind = kind
        self.label = label
        self.fileSystem = fileSystem
        self.cache = cache
        self.cacheID = cacheID
        self.path = start
        PaneRegistry.register(self)
    }

    var endpoint: TransferEndpoint {
        TransferEndpoint(fileSystem: fileSystem, isLocal: kind == .local, label: label)
    }

    var selectedItems: [RemoteItem] { visibleItems.filter { selection.contains($0.path) } }

    // MARK: Navigation

    func navigate(to newPath: RemotePath) {
        history.visit(from: path, to: newPath)
        load(newPath)
    }

    func goBack() {
        guard let previous = history.goBack(from: path) else { return }
        load(previous)
    }

    func goForward() {
        guard let next = history.goForward(from: path) else { return }
        load(next)
    }

    func goUp() {
        guard !path.isRoot else { return }
        let child = path
        navigate(to: path.parent)
        selection = [child]
    }

    func refresh() { load(path, keepSelection: true) }

    func start() { load(path) }

    // MARK: File operations

    /// Creates "untitled folder" and starts inline renaming, like Finder.
    func createFolder() async throws {
        let name = UniqueName.fresh("untitled folder", existing: Set(allItems.map(\.name)))
        let target = path.appending(name)
        try await run { try await self.fileSystem.mkdir(target) }
        await reloadNow()
        selection = [target]
        renamingPath = target
    }

    func createFile() async throws {
        let name = UniqueName.fresh("untitled.txt", existing: Set(allItems.map(\.name)))
        let target = path.appending(name)
        let empty = FileManager.default.temporaryDirectory.appending(path: "vault-empty-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: empty) }
        try await run { try await self.fileSystem.upload(empty, to: target, offset: 0, progress: { _ in }) }
        await reloadNow()
        selection = [target]
        renamingPath = target
    }

    func rename(_ item: RemoteItem, to newName: String) async throws {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != item.name else { return }
        guard UniqueName.isValid(name) else { throw VaultError.remote("“\(name)” is not a valid name.") }
        let target = item.path.parent.appending(name)
        if allItems.contains(where: { $0.path == target }) { throw VaultError.alreadyExists(name) }
        try await run { try await self.fileSystem.rename(item.path, to: target) }
        await reloadNow()
        selection = [target]
    }

    /// Remote: deletes. Local: moves to the Trash, and throws `TrashUnavailable` instead of
    /// deleting for good when the volume has no Trash (unless `permanently`).
    func delete(_ items: [RemoteItem], permanently: Bool = false) async throws {
        try await run {
            for item in items {
                if self.kind == .local, !permanently, let local = self.fileSystem as? LocalFileSystem {
                    try await local.trash(item.path)
                } else {
                    try await self.fileSystem.delete(item.path, recursive: item.kind == .directory)
                }
            }
        }
        selection.subtract(items.map(\.path))
        await reloadNow()
    }

    func chmod(_ items: [RemoteItem], mode: FilePermissions) async throws {
        try await run {
            for item in items { try await self.fileSystem.chmod(item.path, mode: mode) }
        }
        await reloadNow()
    }

    /// "name copy.ext" next to the original. Works for files and folders (recursively).
    func duplicate(_ items: [RemoteItem]) async throws {
        var existing = Set(allItems.map(\.name))
        var created: [RemotePath] = []
        try await run {
            for item in items {
                let name = UniqueName.copy(of: item.name, existing: existing)
                existing.insert(name)
                let target = item.path.parent.appending(name)
                try await FileCopier.copy(item, to: target, from: self.fileSystem, into: self.fileSystem)
                created.append(target)
            }
        }
        await reloadNow()
        selection = Set(created)
    }

    private func run(_ body: @MainActor () async throws -> Void) async throws {
        busyOperations += 1
        defer { busyOperations -= 1 }
        try await body()
    }

    // MARK: Loading

    /// Fetches the current folder from the server, bypassing the cache, and waits for it.
    func reloadNow() async {
        // Many transfers finishing at once each ask for a reload; only the newest may
        // apply its listing, or an older, slower one could hide files that just arrived.
        reloadGeneration += 1
        let generation = reloadGeneration
        isLoading = true
        let folder = path
        let key = CacheKey(connectionID: cacheID, path: folder)
        await cache.invalidate(key)
        loadTask?.cancel()
        do {
            let items = try await fileSystem.list(folder)
            guard generation == reloadGeneration else { return }
            await cache.store(items, for: key)
            // The user may have moved on while this was loading: never show this folder's
            // items under another folder's path.
            guard path == folder, generation == reloadGeneration else { return }
            apply(items, stale: false)
            errorMessage = nil
        } catch {
            guard path == folder, generation == reloadGeneration else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    @ObservationIgnored private var reloadGeneration = 0

    private func load(_ target: RemotePath, keepSelection: Bool = false) {
        loadTask?.cancel()
        reloadGeneration += 1   // an older reloadNow() must not overwrite this load
        let pathChanged = target != path
        path = target
        errorMessage = nil
        isLoading = true
        if pathChanged {
            allItems = []
            visibleItems = []
            if !keepSelection { selection = [] }
        }
        let key = CacheKey(connectionID: cacheID, path: target)
        let fs = fileSystem
        let stream = cache.listing(key, fetch: { try await fs.list(target) })
        loadTask = Task { [weak self] in
            do {
                for try await update in stream {
                    guard let self, !Task.isCancelled else { return }
                    switch update {
                    case .cached(let items, _): self.apply(items, stale: true)
                    case .fresh(let items): self.apply(items, stale: false)
                    }
                }
                guard let self, !Task.isCancelled else { return }
                self.isLoading = false
                self.onVisit?(target)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func apply(_ items: [RemoteItem], stale: Bool) {
        allItems = items
        isStale = stale
        let present = Set(items.map(\.path))
        selection = selection.filter { present.contains($0) }
        recompute()
    }

    /// Sort/filter in the background for big folders; only the latest result is applied.
    private func recompute() {
        recomputeGeneration += 1
        let generation = recomputeGeneration
        let items = allItems, sort = sort, filter = filter, showHidden = showHidden
        if items.count < 2000 {
            visibleItems = FileListing.prepare(items, sort: sort, filter: filter, showHidden: showHidden)
            return
        }
        Task { [weak self] in
            let prepared = await Task.detached(priority: .userInitiated) {
                FileListing.prepare(items, sort: sort, filter: filter, showHidden: showHidden)
            }.value
            guard let self, generation == self.recomputeGeneration else { return }
            self.visibleItems = prepared
        }
    }
}

/// Copies files and folders between any two file systems (remote↔local, or within one)
/// through a temporary file. Stage 4 replaces this with the TransferManager queue.
enum FileCopier {
    static func copy(
        _ item: RemoteItem, to target: RemotePath,
        from source: any RemoteFileSystem, into destination: any RemoteFileSystem
    ) async throws {
        if item.kind == .directory {
            try await destination.mkdir(target)
            for child in try await source.list(item.path) {
                try Task.checkCancellation()
                try await copy(child, to: target.appending(child.name), from: source, into: destination)
            }
            return
        }
        let temp = FileManager.default.temporaryDirectory.appending(path: "vault-copy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await source.download(item.path, to: temp, offset: 0, progress: { _ in })
        try await destination.upload(temp, to: target, offset: 0, progress: { _ in })
    }
}
