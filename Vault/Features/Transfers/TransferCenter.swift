import AppKit
import Observation
import UserNotifications
import VaultModels
import VaultTransfers

/// Main-actor mirror of the `TransferManager` for SwiftUI: the transfer list, the Dock
/// progress bar and notifications when a long transfer finishes in the background.
@MainActor
@Observable
final class TransferCenter {
    let manager: TransferManager
    private(set) var snapshots: [TransferSnapshot] = []

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private let dock = DockProgress()

    init(manager: TransferManager) {
        self.manager = manager
        let updates = manager.updates
        listener = Task { [weak self] in
            for await list in updates {
                self?.apply(list)
            }
        }
    }

    func snapshots(for owner: UUID) -> [TransferSnapshot] {
        snapshots.filter { $0.owner == owner }
    }

    func pause(_ id: UUID) { let m = manager; Task { await m.pause(id) } }
    func resume(_ id: UUID) { let m = manager; Task { await m.resume(id) } }
    func cancel(_ id: UUID) { let m = manager; Task { await m.cancel(id) } }
    func remove(_ id: UUID) { let m = manager; Task { await m.remove(id) } }
    func clearFinished(owner: UUID) { let m = manager; Task { await m.clearFinished(owner: owner) } }

    private func apply(_ list: [TransferSnapshot]) {
        let previous = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0.status) })
        snapshots = list
        for snapshot in list where snapshot.status.isFinished {
            if let before = previous[snapshot.id], !before.isFinished { finished(snapshot) }
        }
        let active = list.filter { $0.status.isActive || $0.status == .paused }
        let total = active.reduce(Int64(0)) { $0 + $1.totalBytes }
        let done = active.reduce(Int64(0)) { $0 + $1.transferredBytes }
        dock.update(count: list.filter(\.status.isActive).count,
                    fraction: total > 0 ? Double(done) / Double(total) : nil)
    }

    /// Notifies only when Vault is in the background and the transfer was big or slow,
    /// or when it failed.
    private func finished(_ snapshot: TransferSnapshot) {
        guard !NSApp.isActive else { return }
        let seconds = snapshot.finishedAt?.timeIntervalSince(snapshot.createdAt) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: snapshot.totalBytes, countStyle: .file)
        switch snapshot.status {
        case .completed where snapshot.totalBytes >= 50_000_000 || seconds >= 20:
            let verb = snapshot.direction == .download ? "Downloaded" : snapshot.direction == .upload ? "Uploaded" : "Copied"
            Task { await Self.notify(title: "\(verb) “\(snapshot.name)”", body: "\(size) to \(snapshot.destinationLabel)") }
        case .failed(let message):
            Task { await Self.notify(title: "Transfer of “\(snapshot.name)” failed", body: message) }
        default:
            break
        }
    }

    private nonisolated static func notify(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Progress bar and count badge on the Dock icon while transfers run.
@MainActor
final class DockProgress {
    private var view: DockProgressView?

    func update(count: Int, fraction: Double?) {
        let tile = NSApp.dockTile
        let badge = count > 0 ? "\(count)" : nil
        if tile.badgeLabel != badge { tile.badgeLabel = badge }
        if count > 0, let fraction {
            if view == nil {
                let view = DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
                tile.contentView = view
                self.view = view
            }
            guard abs((view?.fraction ?? 0) - fraction) > 0.002 else { return }
            view?.fraction = fraction
            tile.display()
        } else if view != nil {
            tile.contentView = nil
            view = nil
            tile.display()
        }
    }
}

final class DockProgressView: NSView {
    var fraction: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let bar = NSRect(x: bounds.width * 0.1, y: bounds.height * 0.06, width: bounds.width * 0.8, height: bounds.height * 0.11)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
        var filled = bar.insetBy(dx: 3, dy: 3)
        filled.size.width = max(filled.height, filled.width * min(1, max(0, fraction)))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: filled.height / 2, yRadius: filled.height / 2).fill()
    }
}
