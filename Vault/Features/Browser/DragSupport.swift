import AppKit
import UniformTypeIdentifiers
import VaultLocal
import VaultModels
import VaultTransfers

extension NSPasteboard.PasteboardType {
    /// A row dragged inside Vault: which pane it came from and its path.
    static let vaultItem = NSPasteboard.PasteboardType("dev.vault.item")
}

struct DraggedItem: Codable {
    let pane: UUID
    let path: String
}

enum DropPayload {
    /// Rows from a Vault pane (this window, another tab or another server).
    case items(pane: UUID, paths: [RemotePath])
    /// Files from Finder or another app.
    case files([URL])
}

/// What a file table needs to accept drops.
struct FileDropHandler {
    let currentPath: RemotePath
    let operation: (DropPayload, RemotePath) -> NSDragOperation
    let perform: (DropPayload, RemotePath) -> Bool
}

enum DragSupport {
    static func payload(from pasteboard: NSPasteboard) -> DropPayload? {
        let decoder = JSONDecoder()
        let dragged = (pasteboard.pasteboardItems ?? []).compactMap { item in
            item.data(forType: .vaultItem).flatMap { try? decoder.decode(DraggedItem.self, from: $0) }
        }
        if let first = dragged.first {
            return .items(pane: first.pane, paths: dragged.filter { $0.pane == first.pane }.map { RemotePath($0.path) })
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? nil : .files(urls)
    }

    static func encoded(_ item: RemoteItem, pane: UUID) -> Data? {
        try? JSONEncoder().encode(DraggedItem(pane: pane, path: item.path.string))
    }

    /// Local rows: a plain file URL (Finder, other apps) plus the Vault type.
    static func localWriter(for item: RemoteItem, pane: UUID) -> NSPasteboardWriting {
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(URL(fileURLWithPath: item.path.string).absoluteString, forType: .fileURL)
        if let data = encoded(item, pane: pane) { pasteboardItem.setData(data, forType: .vaultItem) }
        return pasteboardItem
    }

    /// Remote rows: a file promise that Finder fulfils by downloading through the
    /// transfer queue, plus the Vault type for drops inside the app.
    static func remoteWriter(
        for item: RemoteItem, pane: UUID, source: TransferEndpoint, manager: TransferManager, owner: UUID
    ) -> NSPasteboardWriting {
        let type: UTType = item.isDirectoryLike
            ? .folder
            : UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data
        let handler = PromiseHandler(item: item, source: source, manager: manager, owner: owner)
        let provider = RemoteFilePromiseProvider(fileType: type.identifier, delegate: handler)
        provider.handler = handler
        provider.dragged = encoded(item, pane: pane)
        return provider
    }
}

final class RemoteFilePromiseProvider: NSFilePromiseProvider {
    /// NSFilePromiseProvider keeps its delegate weakly.
    var handler: PromiseHandler?
    var dragged: Data?

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var types = super.writableTypes(for: pasteboard)
        if dragged != nil { types.append(.vaultItem) }
        return types
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .vaultItem { return dragged }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// Downloads a promised item into the folder Finder chose. Runs through the
/// TransferManager, so it shows in the transfers panel and resumes after drops.
final class PromiseHandler: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    let item: RemoteItem
    let source: TransferEndpoint
    let manager: TransferManager
    let owner: UUID
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(item: RemoteItem, source: TransferEndpoint, manager: TransferManager, owner: UUID) {
        self.item = item
        self.source = source
        self.manager = manager
        self.owner = owner
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        item.name
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        queue
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let completion = UncheckedCompletion(call: completionHandler)
        let request = TransferRequest(item: item, destination: RemotePath(url.path))
        let finder = TransferEndpoint(fileSystem: LocalFileSystem(), isLocal: true, label: "Finder")
        let (manager, source, owner) = (manager, source, owner)
        Task {
            let ids = await manager.enqueue(
                [request], from: source, to: finder, owner: owner,
                options: TransferOptions(writeDirectly: true, assumeDestinationFree: true),
                resolver: { _ in ConflictResolution(action: .keepBoth) })
            guard let id = ids.first else { return completion.call(CocoaError(.userCancelled)) }
            let status = await manager.waitUntilFinished(id)
            switch status {
            case .completed: completion.call(nil)
            case .failed(let message): completion.call(VaultError.remote(message))
            default: completion.call(CocoaError(.userCancelled))
            }
        }
    }
}

private struct UncheckedCompletion: @unchecked Sendable {
    let call: (Error?) -> Void
}

/// Finds a pane by id for drops between windows.
@MainActor
enum PaneRegistry {
    private final class WeakPane {
        weak var pane: FilePaneModel?
        init(_ pane: FilePaneModel) { self.pane = pane }
    }

    private static var panes: [UUID: WeakPane] = [:]

    static func register(_ pane: FilePaneModel) {
        panes = panes.filter { $0.value.pane != nil }
        panes[pane.id] = WeakPane(pane)
    }

    static func pane(_ id: UUID) -> FilePaneModel? { panes[id]?.pane }
}
