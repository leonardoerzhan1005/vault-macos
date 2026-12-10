import SwiftUI
import VaultModels
import VaultSFTP

struct RemotePaneView: View {
    @Bindable var pane: FilePaneModel
    let state: SessionState

    var body: some View {
        VStack(spacing: 0) {
            PathBar(path: pane.path) { pane.navigate(to: $0) }
            Divider()
            ZStack {
                FileTableView(
                    items: pane.visibleItems,
                    selection: $pane.selection,
                    sort: $pane.sort,
                    onOpen: { pane.open($0) },
                    onGoUp: { pane.goUp() })
                if pane.visibleItems.isEmpty && !pane.isLoading && pane.errorMessage == nil {
                    Text(pane.filter.isEmpty ? "Empty folder" : "No matches")
                        .foregroundStyle(.secondary)
                }
                if let error = pane.errorMessage {
                    ContentUnavailableView {
                        Label("Cannot open folder", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { pane.refresh() }
                        if !pane.path.isRoot { Button("Go Up") { pane.goUp() } }
                    }
                    .background(.background)
                }
            }
            Divider()
            StatusBar(pane: pane, state: state)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { pane.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!pane.history.canGoBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
                Button { pane.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(!pane.history.canGoForward)
                    .keyboardShortcut("]", modifiers: .command)
                    .help("Forward (⌘])")
                Button { pane.goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                    .disabled(pane.path.isRoot)
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .help("Enclosing Folder (⌘↑)")
            }
            ToolbarItemGroup {
                Toggle(isOn: $pane.showHidden) { Label("Hidden Files", systemImage: "eye") }
                    .keyboardShortcut(".", modifiers: [.command, .shift])
                    .help("Show hidden files (⇧⌘.)")
                Button { pane.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh (⌘R)")
            }
        }
        .searchable(text: $pane.filter, placement: .toolbar, prompt: "Filter")
    }
}

/// Clickable breadcrumbs: / › home › user › site
struct PathBar: View {
    let path: RemotePath
    let onSelect: (RemotePath) -> Void

    var body: some View {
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
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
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
    let state: SessionState

    var body: some View {
        HStack(spacing: 8) {
            stateIndicator
            Spacer()
            if pane.isLoading {
                ProgressView().controlSize(.small)
                Text(pane.isStale ? "Updating…" : "Loading…")
            }
            Text(countText)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }

    private var countText: String {
        let shown = pane.visibleItems.count, total = pane.allItems.count
        let selected = pane.selection.count
        var text = shown == total ? "\(total) items" : "\(shown) of \(total) items"
        if selected > 0 { text += ", \(selected) selected" }
        return text
    }

    @ViewBuilder
    private var stateIndicator: some View {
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
