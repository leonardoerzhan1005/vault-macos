import SwiftData
import SwiftUI
import VaultLocal
import VaultModels
import VaultSFTP
import VaultStore
import VaultTransfers

/// Window content for one server. Shows the lock screen while the vault is locked.
struct SessionWindow: View {
    @Environment(LockController.self) private var lock
    @Query private var connections: [Connection]
    let request: SessionRequest?

    init(request: SessionRequest?) {
        self.request = request
        let id = request?.connectionID ?? UUID()
        _connections = Query(filter: #Predicate<Connection> { $0.id == id })
    }

    var body: some View {
        Group {
            if lock.isLocked {
                LockView()
            } else if let connection = connections.first {
                SessionView(target: SessionTarget(connection), startPath: request?.path)
                    .navigationTitle(connection.name)
                    .navigationSubtitle(connection.address)
            } else if request == nil {
                ServerPicker()
            } else {
                ContentUnavailableView("Server not found", systemImage: "questionmark.folder",
                                       description: Text("It may have been deleted."))
            }
        }
        .frame(minWidth: 720, minHeight: 380)
        .background(WindowAccessor { SessionTabs.adopt($0) })
    }
}

/// A new empty tab (the tab bar's + button): pick a server.
struct ServerPicker: View {
    @Query(sort: \Connection.name) private var connections: [Connection]
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Open a Server").font(.system(size: 22, weight: .bold, design: .rounded))
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(connections) { connection in
                        Button {
                            openWindow(id: "session", value: SessionRequest(connectionID: connection.id))
                            dismiss()
                        } label: {
                            ConnectionRow(connection: connection)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .vaultCard(padding: 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
            }
            .frame(maxWidth: 440, maxHeight: 380)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

struct SessionView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @State private var model: SessionModel
    @SceneStorage("paneLayout") private var storedLayout = PaneLayout.dual.rawValue
    @State private var isChoosingFolder = false

    init(target: SessionTarget, startPath: String?) {
        _model = State(initialValue: SessionModel(target: target, startPath: startPath))
    }

    var body: some View {
        VStack(spacing: 0) {
            productionStripe
            content
            TransfersPanel(center: env.transfers, owner: model.windowID, isExpanded: $model.transfersExpanded)
        }
        .toolbar { toolbar }
        .sheet(item: Binding(get: { model.hostKeyChallenge }, set: { if $0 == nil { model.answerHostKey(false) } })) { challenge in
            HostKeySheet(challenge: challenge) { model.answerHostKey($0) }
        }
        .focusedSceneValue(\.session, model)
        .sheet(item: Binding(get: { model.pendingConflict }, set: { _ in })) { conflict in
            ConflictSheet(conflict: conflict) { model.answerConflict($0) }
        }
        .sheet(item: $model.permissionsRequest) { request in
            PermissionsSheet(items: request.items) { model.applyPermissions(request, mode: $0) }
        }
        .confirmationDialog(
            model.confirmation?.title ?? "",
            isPresented: Binding(get: { model.confirmation != nil }, set: { if !$0 { model.confirmation = nil } }),
            titleVisibility: .visible,
            presenting: model.confirmation
        ) { pending in
            Button(pending.confirmTitle, role: pending.isDestructive ? .destructive : nil) {
                Task { await pending.action() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(pending.message)
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                FolderAccess.shared.grant(url)
                model.localPane.navigate(to: RemotePath(url.path))
            }
        }
        .vaultErrorAlert(env)
        .task {
            model.layout = PaneLayout(rawValue: storedLayout) ?? .dual
            model.onVisit = { path in recordVisit(path) }
            await model.start(env: env)
            markConnected()
        }
        .onChange(of: model.layout) { _, layout in storedLayout = layout.rawValue }
        .onDisappear {
            let model = model
            Task { await model.close() }
        }
    }

    // MARK: Parts

    @ViewBuilder
    private var productionStripe: some View {
        if model.target.isProduction || model.target.color != .none {
            Rectangle()
                .fill(model.target.isProduction ? Color.red : (model.target.color.color ?? .clear))
                .frame(height: model.target.isProduction ? 5 : 3)
                .accessibilityLabel(model.target.isProduction ? "Production server" : "Server color")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let remote = model.remotePane {
            if model.layout == .dual {
                HSplitView {
                    pane(model.localPane, title: "This Mac")
                        .frame(minWidth: 280)
                    pane(remote, title: model.target.name)
                        .frame(minWidth: 280)
                }
            } else {
                pane(remote, title: model.target.name)
            }
        } else if let error = model.connectError {
            VStack(spacing: 16) {
                IconTile(systemImage: "exclamationmark.triangle.fill", tint: Theme.danger, size: 64)
                Text("Could not connect").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(error)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .textSelection(.enabled)
                Button("Try Again") { Task { await model.retry(env: env) } }
                    .buttonStyle(.vaultPrimaryLarge)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(36)
            .vaultCard(padding: 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
        } else {
            VStack(spacing: 18) {
                ZStack {
                    HeroRing(progress: 0.3, diameter: 110, lineWidth: 10) { EmptyView() }
                        .modifier(Spinning())
                    IconTile(systemImage: "server.rack", tint: model.target.color.color, size: 44)
                }
                Text("Connecting to \(model.target.endpoint.displayName)…")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
        }
    }

    private func pane(_ pane: FilePaneModel, title: String) -> some View {
        PaneView(
            pane: pane,
            title: title,
            isActive: model.layout == .dual && model.activeKind == pane.kind,
            menuContext: FileMenuContext(
                isRemote: pane.kind == .remote,
                canTransfer: model.otherPane(than: pane) != nil,
                transferTitle: model.transferTitle(for: pane)),
            state: pane.kind == .remote ? model.state : nil,
            onAction: { action, items in model.perform(action, items: items, in: pane) },
            onFocus: { model.activeKind = pane.kind },
            onChooseFolder: pane.kind == .local ? { isChoosingFolder = true } : nil,
            dragWriter: { [model] item in model.dragWriter(for: item, in: pane) },
            dropHandler: model.dropHandler(for: pane))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        let active = model.activePane
        ToolbarItemGroup(placement: .navigation) {
            Button { active?.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                .disabled(active?.history.canGoBack != true)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back (⌘[)")
            Button { active?.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(active?.history.canGoForward != true)
                .keyboardShortcut("]", modifiers: .command)
                .help("Forward (⌘])")
            Button { active?.goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                .disabled(active?.path.isRoot != false)
                .keyboardShortcut(.upArrow, modifiers: .command)
                .help("Enclosing Folder (⌘↑)")
        }
        ToolbarItemGroup {
            Button {
                if let active { model.perform(.newFolder, items: [], in: active) }
            } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("New Folder (⇧⌘N)")
                .disabled(active == nil)
            Button {
                if let active { model.perform(.transferToOtherPane, items: active.selectedItems, in: active) }
            } label: {
                Label(model.activeKind == .local ? "Upload" : "Download",
                      systemImage: model.activeKind == .local ? "arrow.up.doc" : "arrow.down.doc")
            }
                .help("Copy the selection to the other pane")
                .disabled(active == nil || active?.selection.isEmpty != false || model.layout == .single)
            Toggle(isOn: Binding(
                get: { active?.showHidden ?? false },
                set: { active?.showHidden = $0 })
            ) { Label("Hidden Files", systemImage: "eye") }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .help("Show hidden files (⇧⌘.)")
            Button { active?.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh (⌘R)")
            if !model.editor.sessions.isEmpty {
                EditingMenu(editor: model.editor)
            }
            Button {
                if let active { model.perform(.openInTerminal, items: [], in: active) }
            } label: { Label("Terminal", systemImage: "terminal") }
                .keyboardShortcut("t", modifiers: [.command, .control])
                .help("Open a terminal in this folder (⌃⌘T)")
                .disabled(active == nil)
            Button { model.transfersExpanded.toggle() } label: {
                Label("Transfers", systemImage: "arrow.up.arrow.down.circle")
            }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .help("Show or hide transfers (⌥⌘T)")
            Picker("Layout", selection: $model.layout) {
                Label("Two Panes", systemImage: "rectangle.split.2x1").tag(PaneLayout.dual)
                Label("One Pane", systemImage: "rectangle").tag(PaneLayout.single)
            }
            .pickerStyle(.segmented)
            .help("Show the local folder next to the server")
        }
    }

    // MARK: Persistence

    private func markConnected() {
        guard model.remotePane != nil else { return }
        let id = model.target.connectionID
        let descriptor = FetchDescriptor<Connection>(predicate: #Predicate { $0.id == id })
        if let connection = try? context.fetch(descriptor).first {
            connection.lastConnected = .now
            try? context.save()
        }
    }

    private func recordVisit(_ path: RemotePath) {
        let id = model.target.connectionID
        let value = path.string
        let descriptor = FetchDescriptor<RecentPath>(predicate: #Predicate { $0.connectionID == id && $0.path == value })
        if let existing = try? context.fetch(descriptor).first {
            existing.visitedAt = .now
        } else {
            context.insert(RecentPath(connectionID: id, path: value))
        }
        try? context.save()
    }
}

/// Rotates the connecting ring forever.
private struct Spinning: ViewModifier {
    @State private var angle = 0.0
    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(angle))
            .onAppear {
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { angle = 360 }
            }
    }
}
