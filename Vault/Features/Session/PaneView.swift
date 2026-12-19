import AppKit
import SwiftUI
import VaultModels
import VaultSFTP

/// One pane: header (title, path bar, filter), the file table and a status line.
struct PaneView: View {
    @Bindable var pane: FilePaneModel
    let title: String
    let isActive: Bool
    let menuContext: FileMenuContext
    let state: SessionState?
    let onAction: (FileAction, [RemoteItem]) -> Void
    let onFocus: () -> Void
    var onChooseFolder: (() -> Void)?
    var dragWriter: ((RemoteItem) -> NSPasteboardWriting?)?
    var dropHandler: FileDropHandler?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                IconTile(systemImage: pane.kind == .local ? "laptopcomputer" : "server.rack",
                         tint: isActive ? nil : .gray, size: 24)
                Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                PathBar(path: pane.path) { pane.navigate(to: $0) }
                    .padding(.horizontal, 8)
                    .background(Theme.canvas, in: Capsule())
                if let onChooseFolder {
                    Button { onChooseFolder() } label: { Image(systemName: "folder.badge.plus") }
                        .buttonStyle(.borderless)
                        .help("Give Vault access to another folder on this Mac")
                }
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Filter", text: $pane.filter)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Theme.canvas, in: Capsule())
                .frame(width: 160)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isActive ? Theme.accentStart.opacity(0.07) : Color.clear)
            .overlay(alignment: .bottom) {
                if isActive {
                    Rectangle().fill(Theme.accentGradient).frame(height: 2).accessibilityHidden(true)
                }
            }
            Divider()
            ZStack {
                FileTableView(
                    items: pane.visibleItems,
                    selection: $pane.selection,
                    sort: $pane.sort,
                    renamingPath: pane.renamingPath,
                    menuContext: menuContext,
                    onOpen: { item in
                        if item.isDirectoryLike { pane.navigate(to: item.path) } else { onAction(.open, [item]) }
                    },
                    onGoUp: { pane.goUp() },
                    onAction: onAction,
                    onRename: { item, name in
                        Task {
                            do { try await pane.rename(item, to: name) } catch { report(error) }
                        }
                    },
                    onRenameEnded: { pane.renamingPath = nil },
                    onFocus: onFocus,
                    dragWriter: dragWriter,
                    dropHandler: dropHandler)
                if pane.visibleItems.isEmpty && !pane.isLoading && pane.errorMessage == nil {
                    Text(pane.filter.isEmpty ? "Empty folder" : "No matches").foregroundStyle(.secondary)
                }
                if let error = pane.errorMessage {
                    ContentUnavailableView {
                        Label("Cannot open folder", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { pane.refresh() }
                        if !pane.path.isRoot { Button("Go Up") { pane.goUp() } }
                        if let onChooseFolder { Button("Choose Folder…") { onChooseFolder() } }
                    }
                    .background(.background)
                }
            }
            Divider()
            StatusBar(pane: pane, state: state)
        }
    }

    @Environment(AppEnvironment.self) private var env
    private func report(_ error: Error) { env.present(error, title: "Could not rename") }
}

/// Clickable breadcrumbs: / › home › user › site
struct PathBar: View {
    let path: RemotePath
    let onSelect: (RemotePath) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(path.ancestry, id: \.self) { crumb in
                        if !crumb.isRoot {
                            Image(systemName: "chevron.compact.right")
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        Button(crumb.isRoot ? "/" : crumb.lastComponent) { onSelect(crumb) }
                            .buttonStyle(.borderless)
                            .foregroundStyle(crumb == path ? .primary : .secondary)
                            .accessibilityLabel(crumb.isRoot ? "Root folder" : crumb.lastComponent)
                            .id(crumb)
                    }
                }
                .padding(.vertical, 3)
            }
            .onChange(of: path) { _, new in proxy.scrollTo(new, anchor: .trailing) }
            .onAppear { proxy.scrollTo(path, anchor: .trailing) }
        }
        .frame(maxWidth: .infinity)
        .contextMenu {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path.string, forType: .string)
            }
        }
    }
}

struct StatusBar: View {
    let pane: FilePaneModel
    let state: SessionState?

    var body: some View {
        HStack(spacing: 8) {
            if let state { stateIndicator(state) }
            Spacer()
            if pane.isLoading || pane.busyOperations > 0 {
                ProgressView().controlSize(.small)
                Text(pane.busyOperations > 0 ? "Working…" : (pane.isStale ? "Updating…" : "Loading…"))
            }
            Text(countText)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var countText: String {
        let shown = pane.visibleItems.count, total = pane.allItems.count
        let selected = pane.selection.count
        var text = shown == total ? "\(total) items" : "\(shown) of \(total) items"
        if selected > 0 { text += ", \(selected) selected" }
        return text
    }

    @ViewBuilder
    private func stateIndicator(_ state: SessionState) -> some View {
        switch state {
        case .connected:
            pill("Connected", systemImage: "circle.fill", color: Theme.success)
        case .connecting:
            pill("Connecting…", systemImage: "circle.dotted", color: Theme.accentStart)
        case .reconnecting(let attempt):
            pill("Reconnecting (attempt \(attempt))…", systemImage: "arrow.triangle.2.circlepath", color: Theme.warning)
        case .failed(let message):
            pill(message, systemImage: "exclamationmark.circle.fill", color: Theme.danger)
        case .disconnected, .idle:
            pill("Disconnected", systemImage: "circle", color: .secondary)
        }
    }

    private func pill(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.12), in: Capsule())
    }
}
