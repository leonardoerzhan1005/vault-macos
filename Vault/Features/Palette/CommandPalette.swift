import AppKit
import SwiftData
import SwiftUI
import VaultModels
import VaultStore

/// ⌘K: a Spotlight-style panel to jump to servers, recent folders and commands.
@MainActor
final class PaletteController: NSObject, NSWindowDelegate {
    static let shared = PaletteController()
    private var panel: NSPanel?

    func toggle(env: AppEnvironment, session: SessionModel?, openWindow: OpenWindowAction) {
        if let panel, panel.isVisible {
            close()
            return
        }
        let view = CommandPaletteView(env: env, session: session, openWindow: openWindow) { [weak self] in
            self?.close()
        }
        .modelContainer(env.modelContainer)
        .environment(env)

        let panel = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentViewController = NSHostingController(rootView: view)
        panel.setContentSize(NSSize(width: 640, height: 400))
        panel.delegate = self
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - 320, y: screen.maxY - screen.height * 0.22 - 400))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let icon: String
    let action: @MainActor () -> Void
}

struct CommandPaletteView: View {
    let env: AppEnvironment
    let session: SessionModel?
    let openWindow: OpenWindowAction
    let dismiss: () -> Void

    @Query(sort: \Connection.name) private var connections: [Connection]
    @Query(sort: \RecentPath.visitedAt, order: .reverse) private var recents: [RecentPath]
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    var body: some View {
        let items = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.title3)
                TextField("Servers, recent folders, commands, or a /path", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit { run(items) }
                    .onKeyPress(.downArrow) {
                        selected = min(selected + 1, max(0, items.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        selected = max(selected - 1, 0)
                        return .handled
                    }
                    .onExitCommand { dismiss() }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            if items.isEmpty {
                Text("No matches").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                row(item, isSelected: index == selected)
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selected = index
                                        run(items)
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selected) { _, index in proxy.scrollTo(index) }
                }
            }
        }
        .frame(width: 640, height: 400)
        .background(.regularMaterial)
        .onChange(of: query) { _, _ in selected = 0 }
        .onAppear { focused = true }
    }

    private func row(_ item: PaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.icon)
                .frame(width: 22)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.clear),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func run(_ items: [PaletteItem]) {
        guard selected < items.count else { return }
        let action = items[selected].action
        dismiss()
        action()
    }

    // MARK: Items

    private var results: [PaletteItem] {
        let text = query.trimmingCharacters(in: .whitespaces)
        var items: [PaletteItem] = []
        if let session, text.hasPrefix("/") {
            let path = RemotePath(text)
            items.append(PaletteItem(
                id: "goto", title: "Go to \(path.string)", subtitle: "on \(session.target.name)", icon: "arrow.right.circle"
            ) { session.remotePane?.navigate(to: path) })
        }
        let all = serverItems + recentItems + commandItems
        guard !text.isEmpty else { return items + all.prefix(40) }
        let scored = all.compactMap { item -> (PaletteItem, Int)? in
            let haystack = item.subtitle.map { "\(item.title) \($0)" } ?? item.title
            return FuzzyMatch.score(text, in: haystack).map { (item, $0) }
        }
        return items + scored.sorted { $0.1 > $1.1 }.prefix(40).map(\.0)
    }

    private var serverItems: [PaletteItem] {
        connections
            .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
            .map { connection in
                let id = connection.id
                return PaletteItem(
                    id: "server-\(id)", title: connection.name, subtitle: connection.address,
                    icon: connection.isProduction ? "exclamationmark.shield" : "server.rack"
                ) { openWindow(id: "session", value: SessionRequest(connectionID: id)) }
            }
    }

    private var recentItems: [PaletteItem] {
        let names = Dictionary(connections.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return recents.prefix(30).compactMap { recent in
            guard let name = names[recent.connectionID] else { return nil }
            let id = recent.connectionID, path = recent.path
            return PaletteItem(
                id: "recent-\(id)-\(path)", title: path, subtitle: name, icon: "clock"
            ) { openWindow(id: "session", value: SessionRequest(connectionID: id, path: path)) }
        }
    }

    private var commandItems: [PaletteItem] {
        func sheet(_ id: String, _ title: String, _ icon: String, _ sheet: AppSheet) -> PaletteItem {
            PaletteItem(id: id, title: title, subtitle: "Command", icon: icon) {
                openWindow(id: "main")
                env.activeSheet = sheet
            }
        }
        var items = [
            sheet("new", "New Server…", "plus.circle", .newConnection),
            sheet("keys", "SSH Keys…", "key", .keys),
            sheet("import", "Import Hosts from SSH Config…", "square.and.arrow.down", .importSSHConfig),
            sheet("export", "Export Encrypted Backup…", "lock.doc", .exportBackup),
            PaletteItem(id: "settings", title: "Settings…", subtitle: "Command", icon: "gearshape") {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            },
            PaletteItem(id: "lock", title: "Lock Vault", subtitle: "Command", icon: "lock") {
                env.lock.lock(reason: .manual)
            },
        ]
        if let session {
            items.append(PaletteItem(id: "transfers", title: "Show Transfers", subtitle: session.target.name, icon: "arrow.up.arrow.down") {
                session.transfersExpanded = true
            })
            if let pane = session.activePane {
                items.append(PaletteItem(id: "hidden", title: pane.showHidden ? "Hide Hidden Files" : "Show Hidden Files",
                                         subtitle: session.target.name, icon: "eye") { pane.showHidden.toggle() })
                items.append(PaletteItem(id: "refresh", title: "Refresh", subtitle: session.target.name, icon: "arrow.clockwise") {
                    pane.refresh()
                })
            }
        }
        return items
    }
}
