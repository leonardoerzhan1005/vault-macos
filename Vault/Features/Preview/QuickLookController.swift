import AppKit
import Quartz
import VaultModels

/// Space bar preview. Local files are shown in place; remote files are first copied into
/// the preview cache (the first one is shown as soon as it arrives).
@MainActor
final class QuickLookController {
    static let shared = QuickLookController()

    let source = QuickLookSource()
    private weak var activeTable: NSTableView?
    private var loading: Task<Void, Never>?

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func isControlled(by table: NSTableView) -> Bool { isVisible && activeTable === table }

    func toggle(_ items: [RemoteItem], pane: FilePaneModel, connection: UUID, onError: @escaping @MainActor (Error) -> Void) {
        if isVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        show(items, pane: pane, connection: connection, onError: onError)
    }

    func show(_ items: [RemoteItem], pane: FilePaneModel, connection: UUID, onError: @escaping @MainActor (Error) -> Void) {
        loading?.cancel()
        let previewable = items.filter { pane.kind == .local || !$0.isDirectoryLike }
        guard !previewable.isEmpty else { return }
        if pane.kind == .local {
            present(previewable.map { URL(fileURLWithPath: $0.path.string) })
            return
        }
        let fs = pane.fileSystem
        loading = Task {
            var urls: [URL] = []
            do {
                for item in previewable.prefix(50) {
                    urls.append(try await PreviewCache.localCopy(of: item, from: fs, connection: connection))
                    try Task.checkCancellation()
                    present(urls)
                }
            } catch is CancellationError {
            } catch {
                onError(error)
            }
        }
    }

    private func present(_ urls: [URL]) {
        source.box.urls = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Panel control (called by the table that is first responder)

    func attach(_ table: NSTableView) {
        activeTable = table
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = source
        panel.delegate = source
    }

    func detach() {
        loading?.cancel()
        activeTable = nil
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = nil
        panel.delegate = nil
    }

    /// ↑/↓ pressed while the panel is key: move the table selection, the preview follows.
    func moveSelection(by delta: Int) -> Bool {
        guard let table = activeTable else { return false }
        let row = (delta > 0 ? table.selectedRowIndexes.last : table.selectedRowIndexes.first).map { $0 + delta } ?? 0
        guard row >= 0, row < table.numberOfRows else { return true }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        return true
    }
}

final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [URL] = []

    var urls: [URL] {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class QuickLookSource: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let box = URLBox()

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        box.urls.count
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let urls = box.urls
        return index < urls.count ? urls[index] as NSURL : nil
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126 else { return false }
        let delta = event.keyCode == 125 ? 1 : -1
        return MainActor.assumeIsolated { QuickLookController.shared.moveSelection(by: delta) }
    }
}
