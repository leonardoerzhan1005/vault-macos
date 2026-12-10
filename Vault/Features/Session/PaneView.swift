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
    @AppStorage("fileListZoom") private var zoom = 1.0

    var body: some View {
        VStack(spacing: 0) {
            ClassicPathBar(path: pane.path, rootTitle: pane.kind == .remote ? title : nil) {
                pane.navigate(to: $0)
            } trailing: {
                if let onChooseFolder {
                    Button { onChooseFolder() } label: { Image(systemName: "folder.badge.plus") }
                        .buttonStyle(ClassicBarButtonStyle())
                        .help("Give Vault access to another folder on this Mac")
                }
                Button { onAction(.quickLook, pane.selectedItems) } label: {
                    Label("Preview", systemImage: "eye")
                }
                .buttonStyle(ClassicBarButtonStyle())
                .disabled(pane.selection.isEmpty)
                .help("Quick Look (Space)")
                TextField("Filter", text: $pane.filter)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 110)
            }
            .opacity(isActive || pane.kind == .remote ? 1 : 0.92)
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
                    dropHandler: dropHandler,
                    zoom: zoom)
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
    @AppStorage("fileListZoom") private var zoom = 1.0

    var body: some View {
        HStack(spacing: 8) {
            if let state { stateIndicator(state) }
            Spacer()
            if pane.isLoading || pane.busyOperations > 0 {
                ProgressView().controlSize(.small)
                Text(pane.busyOperations > 0 ? "Working…" : (pane.isStale ? "Updating…" : "Loading…"))
            }
            Text(countText)
            zoomSlider
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 20)
        .background(Classic.barGradient.opacity(0.6))
    }

    /// Same control as the card-size slider under the Sites grid: scales rows, text and icons.
    private var zoomSlider: some View {
        HStack(spacing: 4) {
            Image(systemName: "list.bullet").font(.system(size: 8))
            Slider(value: $zoom, in: FileTableView.zoomRange, step: 0.05)
                .controlSize(.mini)
                .frame(width: 90)
            Image(systemName: "list.bullet").font(.system(size: 12))
        }
        .padding(.leading, 6)
        .help("Row size")
        .accessibilityLabel("Row size")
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
            Label("Connected", systemImage: "circle.fill").foregroundStyle(.green)
        case .connecting:
            Label("Connecting…", systemImage: "circle.dotted")
        case .reconnecting(let attempt):
            Label("Reconnecting (attempt \(attempt))…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .disconnected, .idle:
            Label("Disconnected", systemImage: "circle").foregroundStyle(.secondary)
        }
    }
}
