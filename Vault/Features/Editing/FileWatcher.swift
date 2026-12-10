import Darwin
import Foundation

/// Watches one file with DispatchSource. Editors often save atomically (write a new file,
/// rename it over the old one), which replaces the inode, so the folder is watched too and
/// the file watch is re-armed after every event.
final class FileWatcher: @unchecked Sendable {
    private let url: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "dev.vault.file-watcher")
    private var folderSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.onChange = onChange
        queue.async { [self] in
            folderSource = makeSource(url.deletingLastPathComponent().path, events: [.write])
            fileSource = makeSource(url.path, events: [.write, .extend, .delete, .rename, .attrib])
        }
    }

    func stop() {
        queue.async { [self] in
            folderSource?.cancel()
            fileSource?.cancel()
            folderSource = nil
            fileSource = nil
        }
    }

    private func makeSource(_ path: String, events: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let descriptor = Darwin.open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setEventHandler { [weak self] in self?.changed() }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        return source
    }

    /// Runs on `queue`.
    private func changed() {
        guard folderSource != nil else { return }
        fileSource?.cancel()
        fileSource = makeSource(url.path, events: [.write, .extend, .delete, .rename, .attrib])
        onChange()
    }
}
