import Foundation
import Observation
import VaultCache
import VaultModels

/// State of one file pane (remote now, local in stage 3): path, history, listing, sorting, filter.
@MainActor
@Observable
final class FilePaneModel {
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

    var selection: Set<RemotePath> = []
    var sort = FileSort() { didSet { if sort != oldValue { recompute() } } }
    var filter = "" { didSet { if filter != oldValue { recompute() } } }
    var showHidden = false { didSet { if showHidden != oldValue { recompute() } } }

    /// Called after every successful navigation (recent folders, window restoration).
    @ObservationIgnored var onVisit: ((RemotePath) -> Void)?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var recomputeGeneration = 0

    init(fileSystem: any RemoteFileSystem, cache: DirectoryCache, cacheID: UUID, start: RemotePath) {
        self.fileSystem = fileSystem
        self.cache = cache
        self.cacheID = cacheID
        self.path = start
    }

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

    func refresh() { load(path) }

    func open(_ item: RemoteItem) {
        if item.isDirectoryLike { navigate(to: item.path) }
        // Files: Quick Look / download arrive in later stages.
    }

    func start() { load(path) }

    // MARK: Loading

    private func load(_ target: RemotePath) {
        loadTask?.cancel()
        let pathChanged = target != path
        path = target
        errorMessage = nil
        isLoading = true
        if pathChanged {
            allItems = []
            visibleItems = []
            selection = []
        }
        let key = CacheKey(connectionID: cacheID, path: target)
        let fs = fileSystem
        let stream = cache.listing(key, fetch: { try await fs.list(target) })
        loadTask = Task { [weak self] in
            do {
                for try await update in stream {
                    guard let self, !Task.isCancelled else { return }
                    switch update {
                    case .cached(let items, _):
                        self.apply(items, stale: true)
                    case .fresh(let items):
                        self.apply(items, stale: false)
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
        recompute()
    }

    /// Sort/filter in the background; only the latest result is applied.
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
