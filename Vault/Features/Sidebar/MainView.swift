import SwiftData
import SwiftUI
import VaultModels
import VaultStore

/// Sidebar selection: the same connection can appear in Favorites, Recent and its folder.
struct SidebarSelection: Hashable {
    enum Section: Hashable { case favorites, recent, folder(UUID), ungrouped }
    let section: Section
    let connectionID: UUID
}

struct MainView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @Query(sort: \Connection.name) private var connections: [Connection]
    @Query(sort: [SortDescriptor(\ConnectionFolder.sortIndex), SortDescriptor(\ConnectionFolder.name)])
    private var folders: [ConnectionFolder]

    @State private var selection: SidebarSelection?
    @State private var search = ""
    @State private var newFolderName = ""
    @State private var isNamingFolder = false
    @State private var pendingDelete: Connection?

    var body: some View {
        @Bindable var env = env
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 380)
        } detail: {
            if let connection = selectedConnection {
                ConnectionDetailView(connection: connection)
            } else {
                DashboardView { connection in
                    let section: SidebarSelection.Section = connection.folder.map { .folder($0.id) } ?? .ungrouped
                    selection = SidebarSelection(section: section, connectionID: connection.id)
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Name, host or tag")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("New Folder…") { isNamingFolder = true }
                    Button("Import from SSH Config…") { env.activeSheet = .importSSHConfig }
                    Button("SSH Keys…") { env.activeSheet = .keys }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                Button { env.activeSheet = .newConnection } label: {
                    Label("New Connection", systemImage: "plus")
                }
                .help("New Connection (⌘N)")
            }
        }
        .sheet(item: $env.activeSheet) { sheet in
            sheetView(sheet)
                .environment(env)
                .modelContext(context)
        }
        .alert("New Folder", isPresented: $isNamingFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) { if let c = pendingDelete { delete(c) } }
        } message: {
            Text(pendingDelete?.isProduction == true
                 ? "This is a PRODUCTION server. Its saved password is removed from the Keychain."
                 : "Its saved password is removed from the Keychain.")
        }
        .vaultErrorAlert(env, onlyWithoutSheet: true)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section {
                Button { selection = nil } label: {
                    HStack(spacing: 10) {
                        IconTile(systemImage: "square.grid.2x2.fill", size: 26)
                        Text("Dashboard").font(.body.weight(.semibold))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                    .background(selection == nil ? Theme.accentStart.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: Theme.tileRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == nil ? .isSelected : [])
            }
            let visible = filtered
            let favorites = visible.filter(\.isFavorite)
            if !favorites.isEmpty {
                Section("Favorites") { rows(favorites, in: .favorites) }
            }
            let recent = visible.filter { $0.lastConnected != nil }
                .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
                .prefix(5)
            if !recent.isEmpty {
                Section("Recent") { rows(Array(recent), in: .recent) }
            }
            ForEach(folders) { folder in
                let items = visible.filter { $0.folder?.id == folder.id }
                Section {
                    rows(items, in: .folder(folder.id))
                } header: {
                    Text(folder.name)
                        .contextMenu {
                            Button("Delete Folder") { context.delete(folder); try? context.save() }
                        }
                }
            }
            let ungrouped = visible.filter { $0.folder == nil }
            if !ungrouped.isEmpty || folders.isEmpty {
                Section(folders.isEmpty ? "Servers" : "Other") { rows(ungrouped, in: .ungrouped) }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: SidebarSelection.self) { items in
            if let id = items.first?.connectionID, let connection = connections.first(where: { $0.id == id }) {
                contextMenu(for: connection)
            }
        } primaryAction: { items in
            // Double-click or Return opens a session.
            if let id = items.first?.connectionID { openWindow(id: "session", value: SessionRequest(connectionID: id)) }
        }
        .overlay {
            if connections.isEmpty {
                ContentUnavailableView {
                    Label("No Servers Yet", systemImage: "server.rack")
                } description: {
                    Text("Add a server or import hosts from your SSH config.")
                } actions: {
                    Button("New Connection") { env.activeSheet = .newConnection }
                    Button("Import SSH Config…") { env.activeSheet = .importSSHConfig }
                }
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    @ViewBuilder
    private func rows(_ items: [Connection], in section: SidebarSelection.Section) -> some View {
        ForEach(items) { connection in
            ConnectionRow(connection: connection)
                .tag(SidebarSelection(section: section, connectionID: connection.id))
        }
    }

    @ViewBuilder
    private func contextMenu(for connection: Connection) -> some View {
        Button("Connect") { openWindow(id: "session", value: SessionRequest(connectionID: connection.id)) }
        Divider()
        Button("Edit…") { env.activeSheet = .editConnection(connection.id) }
        Button(connection.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            connection.isFavorite.toggle()
            try? context.save()
        }
        Menu("Move to Folder") {
            Button("None") { connection.folder = nil; try? context.save() }
            ForEach(folders) { folder in
                Button(folder.name) { connection.folder = folder; try? context.save() }
            }
        }
        if connection.authType == .password {
            Button("Copy Password") { copyPassword(connection) }
        }
        Button("Copy SSH Command") { env.clipboard.copy(SSHCommand.make(for: connection)) }
        Divider()
        Button("Delete…", role: .destructive) { pendingDelete = connection }
    }

    // MARK: Data

    private var filtered: [Connection] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return connections }
        return connections.filter {
            $0.name.lowercased().contains(query) || $0.host.lowercased().contains(query)
                || $0.username.lowercased().contains(query)
                || $0.tags.contains { $0.lowercased().contains(query) }
        }
    }

    private var selectedConnection: Connection? {
        guard let id = selection?.connectionID else { return nil }
        return connections.first { $0.id == id }
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespaces)
        newFolderName = ""
        guard !name.isEmpty else { return }
        context.insert(ConnectionFolder(name: name, sortIndex: (folders.map(\.sortIndex).max() ?? 0) + 1))
        try? context.save()
    }

    private func delete(_ connection: Connection) {
        let id = connection.id
        if selection?.connectionID == id { selection = nil }
        context.delete(connection)
        do {
            try context.save()
        } catch {
            env.present(error, title: "Could not delete the server")
        }
        Task {
            do { try await env.secrets.removeAll(for: id) } catch { env.present(error) }
        }
    }

    private func copyPassword(_ connection: Connection) {
        let id = connection.id
        Task {
            do {
                if let password = try await env.secrets.password(for: id, reason: "copy the server password") {
                    env.clipboard.copySecret(password)
                } else {
                    env.presentedError = PresentedError(title: "No saved password", message: "This server has no password in the Keychain.")
                }
            } catch {
                env.present(error, title: "Could not read the password")
            }
        }
    }

    @ViewBuilder
    private func sheetView(_ sheet: AppSheet) -> some View {
        switch sheet {
        case .newConnection:
            ConnectionEditorView(connection: nil)
        case .editConnection(let id):
            ConnectionEditorView(connection: connections.first { $0.id == id })
        case .keys:
            KeysView()
        case .importSSHConfig:
            SSHConfigImportView()
        case .exportBackup:
            BackupExportView()
        case .importBackup:
            BackupImportView()
        }
    }
}

enum SSHCommand {
    static func make(for connection: Connection) -> String {
        var parts = ["ssh"]
        if connection.port != 22 { parts += ["-p", String(connection.port)] }
        parts.append(connection.username.isEmpty ? connection.host : "\(connection.username)@\(connection.host)")
        return parts.joined(separator: " ")
    }
}
