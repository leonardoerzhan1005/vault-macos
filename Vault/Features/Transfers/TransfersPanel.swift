import AppKit
import SwiftUI
import VaultModels
import VaultTransfers

/// Collapsible "Transfers" bar at the bottom of a session window.
struct TransfersPanel: View {
    let center: TransferCenter
    let owner: UUID
    @Binding var isExpanded: Bool

    var body: some View {
        let items = center.snapshots(for: owner)
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button {
                    isExpanded.toggle()
                } label: {
                    Label("Transfers", systemImage: isExpanded ? "chevron.down" : "chevron.up")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .help(isExpanded ? "Hide transfers (⌥⌘T)" : "Show transfers (⌥⌘T)")
                Text(summary(items)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if items.contains(where: \.status.isFinished) {
                    Button("Clear Finished") { center.clearFinished(owner: owner) }
                        .buttonStyle(.borderless)
                }
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            if isExpanded {
                Divider()
                if items.isEmpty {
                    Text("Drag files between the panes, from Finder, or to Finder to transfer them.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    List(items) { snapshot in
                        TransferRow(snapshot: snapshot, center: center)
                    }
                    .listStyle(.plain)
                    .frame(height: min(220, CGFloat(items.count) * 54 + 8))
                }
            }
        }
        .background(.bar)
    }

    private func summary(_ items: [TransferSnapshot]) -> String {
        let active = items.filter(\.status.isActive)
        guard !active.isEmpty else {
            let failed = items.filter { if case .failed = $0.status { true } else { false } }.count
            return failed > 0 ? "\(failed) failed" : ""
        }
        let speed = active.reduce(0) { $0 + $1.bytesPerSecond }
        var text = "\(active.count) active"
        if speed > 0 { text += " · \(TransferFormat.bytes(Int64(speed)))/s" }
        return text
    }
}

struct TransferRow: View {
    let snapshot: TransferSnapshot
    let center: TransferCenter

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemImage: icon, tint: iconTint, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(snapshot.name).lineLimit(1).truncationMode(.middle)
                    Text("→ \(snapshot.destinationLabel): \(snapshot.destination.string)")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                if showsBar {
                    GradientProgressBar(fraction: snapshot.fraction)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(detailColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            buttons
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch snapshot.direction {
        case .upload: "arrow.up"
        case .download: "arrow.down"
        case .copy: "arrow.left.arrow.right"
        }
    }

    private var iconTint: Color? {
        switch snapshot.status {
        case .failed: Theme.danger
        case .completed: Theme.success
        case .waitingForConnection, .paused: Theme.warning
        case .cancelled, .skipped: .gray
        default: nil
        }
    }

    private var showsBar: Bool {
        switch snapshot.status {
        case .running, .paused, .waitingForConnection: true
        default: false
        }
    }

    private var amount: String {
        "\(TransferFormat.bytes(snapshot.transferredBytes)) of \(TransferFormat.bytes(snapshot.totalBytes))"
    }

    private var files: String {
        snapshot.isFolder && snapshot.filesTotal > 0 ? " · \(snapshot.filesDone) of \(snapshot.filesTotal) files" : ""
    }

    private var detail: String {
        switch snapshot.status {
        case .queued: return "Waiting…"
        case .preparing: return "Preparing…"
        case .running:
            var text = amount
            if snapshot.bytesPerSecond > 0 { text += " · \(TransferFormat.bytes(Int64(snapshot.bytesPerSecond)))/s" }
            if let seconds = snapshot.secondsRemaining { text += " · \(TransferFormat.duration(seconds)) left" }
            return text + files
        case .waitingForConnection(let attempt): return "Connection lost. Retrying (attempt \(attempt))…"
        case .paused: return "Paused · " + amount
        case .completed:
            let skipped = snapshot.filesSkipped > 0 ? " · \(snapshot.filesSkipped) skipped" : ""
            return "Done · \(TransferFormat.bytes(snapshot.totalBytes))" + skipped
        case .skipped: return "Skipped: already exists"
        case .failed(let message): return message
        case .cancelled: return "Cancelled"
        }
    }

    private var detailColor: Color {
        switch snapshot.status {
        case .failed: Theme.danger
        case .waitingForConnection: Theme.warning
        default: .secondary
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 4) {
            switch snapshot.status {
            case .queued, .preparing, .running, .waitingForConnection:
                iconButton("pause.circle", "Pause") { center.pause(snapshot.id) }
                iconButton("xmark.circle", "Cancel") { center.cancel(snapshot.id) }
            case .paused:
                iconButton("play.circle", "Resume") { center.resume(snapshot.id) }
                iconButton("xmark.circle", "Cancel") { center.cancel(snapshot.id) }
            case .failed:
                iconButton("arrow.clockwise.circle", "Retry") { center.resume(snapshot.id) }
                iconButton("xmark.circle", "Remove") { center.remove(snapshot.id) }
            case .completed, .skipped, .cancelled:
                if snapshot.direction == .download && snapshot.status == .completed {
                    iconButton("magnifyingglass.circle", "Show in Finder") {
                        let url = URL(fileURLWithPath: snapshot.destination.appending(snapshot.name).string)
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                iconButton("xmark.circle", "Remove from list") { center.remove(snapshot.id) }
            }
        }
    }

    private func iconButton(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.title3) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
    }
}

/// Thin rounded progress bar filled with the accent gradient.
struct GradientProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.accentStart.opacity(0.12))
                Capsule()
                    .fill(Theme.accentGradient)
                    .frame(width: proxy.size.width * max(0, min(fraction, 1)))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.2), value: fraction)
        .accessibilityElement()
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

enum TransferFormat {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.up)).formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }
}
