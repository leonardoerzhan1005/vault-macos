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
    /// Once a session has been shown it stays alive under the lock screen: locking must not
    /// cancel transfers or drop edits that are still uploading.
    @State private var hasUnlocked = false

    init(request: SessionRequest?) {
        self.request = request
        let id = request?.connectionID ?? UUID()
        _connections = Query(filter: #Predicate<Connection> { $0.id == id })
    }

    var body: some View {
        Group {
            if let connection = connections.first, hasUnlocked || !lock.isLocked {
                SessionView(target: SessionTarget(connection), startPath: request?.path)
                    .navigationTitle(connection.name)
                    .navigationSubtitle(connection.address)
                    .overlay {
                        if lock.isLocked {
                            LockView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(.windowBackground)
                        }
                    }
                    .toolbar(lock.isLocked ? .hidden : .visible, for: .windowToolbar)
                    .accessibilityHidden(lock.isLocked)
            } else if lock.isLocked {
                LockView()
            } else if request == nil {
                ServerPicker()
            } else {
                ContentUnavailableView("Server not found", systemImage: "questionmark.folder",
                                       description: Text("It may have been deleted."))
            }
        }
        .frame(minWidth: 720, minHeight: 380)
        .background(WindowAccessor { SessionTabs.adopt($0) })
        .onChange(of: lock.isLocked, initial: true) { _, locked in
            if !locked { hasUnlocked = true }
        }
    }
}

/// A new empty tab (the tab bar's + button): pick a server.
struct ServerPicker: View {
    @Query(sort: \Connection.name) private var connections: [Connection]
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text("Open a Server").font(.title2.weight(.semibold))
            List(connections) { connection in
                Button {
                    openWindow(id: "session", value: SessionRequest(connectionID: connection.id))
                    dismiss()
                } label: {
                    LabeledContent(connection.name, value: connection.address)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 420, maxHeight: 360)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Holds the window's model. It is created once, when the view first appears: a
/// `State(initialValue: SessionModel(…))` in init would build a new (discarded) model,
/// pane models and edit controller every time the parent re-evaluates.
struct SessionView: View {
    let target: SessionTarget
    let startPath: String?
    @State private var model: SessionModel?

    init(target: SessionTarget, startPath: String?) {
        self.target = target
        self.startPath = startPath
    }

    var body: some View {
        if let model {
            SessionContent(model: model)
        } else {
            Color.clear.onAppear { model = SessionModel(target: target, startPath: startPath) }
        }
    }
}

/// The sheets of a session window, one at a time: a transfer conflict arriving while
/// another sheet is up waits its turn instead of being dropped (which froze the transfer).
private enum SessionSheet: Identifiable {
    case hostKey(HostKeyChallenge)
    case conflict(TransferConflict)
    case permissions(PermissionsRequest)

    var id: String {
        switch self {
        case .hostKey(let challenge): "host-\(challenge.id)"
        case .conflict(let conflict): "conflict-\(conflict.id)"
        case .permissions(let request): "permissions-\(request.id)"
        }
    }
}

struct SessionContent: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Bindable var model: SessionModel
    @SceneStorage("paneLayout") private var storedLayout = PaneLayout.dual.rawValue
    @State private var isChoosingFolder = false
    /// Which sheet is on screen, so a dismissal clears only that request.
    @State private var presentedSheet: String?

    private var sheet: Binding<SessionSheet?> {
        Binding(get: {
            if let challenge = model.hostKeyChallenge { return .hostKey(challenge) }
            if let conflict = model.pendingConflict { return .conflict(conflict) }
            if let request = model.permissionsRequest { return .permissions(request) }
            return nil
        }, set: { newValue in
            guard newValue == nil, let shown = presentedSheet else { return }
            presentedSheet = nil
            // Dismissed: a host key without an answer counts as rejected, permissions as
            // cancelled; a conflict is only ever closed by answering it.
            if shown.hasPrefix("host-"), let challenge = model.hostKeyChallenge, shown == "host-\(challenge.id)" {
                model.answerHostKey(false)
            } else if shown.hasPrefix("permissions-"), let request = model.permissionsRequest, shown == "permissions-\(request.id)" {
                model.permissionsRequest = nil
            }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            productionStripe
            SessionShelf(model: model)
            if let document = model.selectedDocument {
                EditorView(document: document, model: model)
            } else if model.showsAudit {
                AuditView(model: model)
            } else if model.showsLoad {
                LoadView(model: model)
            } else {
                content
            }
            if model.selectedDocument == nil {
                SessionBottomBar(model: model, center: env.transfers)
            }
        }
        .toolbar { toolbar }
        .sheet(item: sheet) { sheet in
            Group {
                switch sheet {
                case .hostKey(let challenge):
                    HostKeySheet(challenge: challenge) { model.answerHostKey($0) }
                case .conflict(let conflict):
                    ConflictSheet(conflict: conflict) { model.answerConflict($0) }
                        .interactiveDismissDisabled()
                case .permissions(let request):
                    PermissionsSheet(items: request.items) { model.applyPermissions(request, mode: $0) }
                }
            }
            .onAppear { presentedSheet = sheet.id }
        }
        .focusedSceneValue(\.session, model)
        .confirmationDialog(
            model.confirmation?.title ?? "",
            isPresented: Binding(get: { model.confirmation != nil }, set: { if !$0 { model.dismissConfirmation() } }),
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
            Task {
                await model.saveDocumentsBeforeClosing()
                await model.close()
            }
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
                    VStack(spacing: 0) {
                        SidebarStrip(tab: $model.sidebarTab, badge: env.transfers.snapshots(for: model.windowID).filter(\.status.isActive).count)
                        switch model.sidebarTab {
                        case .local:
                            pane(model.localPane, title: "This Mac")
                        case .transfers:
                            TransfersList(center: env.transfers, owner: model.windowID)
                        case .info:
                            SessionInfoView(model: model)
                        }
                    }
                    .frame(minWidth: 260, idealWidth: 340)
                    pane(remote, title: model.target.name)
                        .frame(minWidth: 320)
                }
            } else {
                pane(remote, title: model.target.name)
            }
        } else if let error = model.connectError {
            ContentUnavailableView {
                Label("Could not connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await model.retry(env: env) } }
                    .keyboardShortcut(.defaultAction)
            }
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(model.target.endpoint.displayName)…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .disabled(active?.history.canGoBack != true || model.selectedDocument != nil)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back (⌘[)")
            Button { active?.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                .disabled(active?.history.canGoForward != true || model.selectedDocument != nil)
                .keyboardShortcut("]", modifiers: .command)
                .help("Forward (⌘])")
            Button { active?.goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                .disabled(active?.path.isRoot != false || model.selectedDocument != nil)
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
            Button {
                let showing = model.layout == .dual && model.sidebarTab == .transfers
                model.layout = .dual
                model.sidebarTab = showing ? .local : .transfers
            } label: {
                Label("Transfers", systemImage: "arrow.up.arrow.down.circle")
            }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .help("Show or hide transfers (⌥⌘T)")
            Picker("Layout", selection: $model.layout) {
                Label("Sidebar", systemImage: "sidebar.left").tag(PaneLayout.dual)
                Label("Server Only", systemImage: "rectangle").tag(PaneLayout.single)
            }
            .pickerStyle(.segmented)
            .help("Show the sidebar with your Mac's files, transfers and server info")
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
