import SwiftData
import SwiftUI
import VaultAudit
import VaultModels
import VaultStore

/// Groups in the sidebar; the shelf shows the servers of the selected group.
enum SiteGroup: Hashable {
    case all, favorites, recent, production, folder(UUID)
}

struct MainView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.modelContext) private var context
    @Environment(\.openWindow) private var openWindow
    @Query(sort: \Connection.name) private var connections: [Connection]
    @Query(sort: [SortDescriptor(\ConnectionFolder.sortIndex), SortDescriptor(\ConnectionFolder.name)])
    private var folders: [ConnectionFolder]

    @State private var group: SiteGroup? = .all
    @State private var selectedSite: UUID?
    @State private var showsInspector = true
    @State private var search = ""
    @State private var newFolderName = ""
    @State private var isNamingFolder = false
    @State private var pendingDelete: Connection?

    var body: some View {
        @Bindable var env = env
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 300)
        } detail: {
            // A fixed-width details panel next to the grid (not .inspector): the inspector's
            // changing min size inside NavigationSplitView sent AppKit into an endless
            // layout loop and crashed the window.
            HStack(spacing: 0) {
                SitesGrid(
                    connections: shelfSites,
                    selection: $selectedSite,
                    onOpen: { openWindow(id: "session", value: SessionRequest(connectionID: $0.id)) },
                    onAdd: { env.activeSheet = .newConnection }
                ) { connection in
                    contextMenu(for: connection)
                }
                .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                if showsInspector {
                    Divider()
                    Group {
                        if let connection = selectedConnection {
                            ConnectionDetailView(connection: connection)
                        } else {
                            ContentUnavailableView(
                                "No Site Selected", systemImage: "server.rack",
                                description: Text("Click a site to see its details. Double-click to connect."))
                        }
                    }
                    .frame(width: 300)
                    .frame(maxHeight: .infinity)
                }
            }
            .navigationSplitViewColumnWidth(min: 580, ideal: 820)
        }
        .navigationTitle("Sites")
        .searchable(text: $search, placement: .toolbar, prompt: "Name, host or tag")
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    Button("New Folder…") { isNamingFolder = true }
                    Button("Import from SSH Config…") { env.activeSheet = .importSSHConfig }
                    Button("SSH Keys…") { env.activeSheet = .keys }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                Button { openWindow(id: "monitoring") } label: {
                    Label("Monitoring", systemImage: env.monitor.overallStatus >= .warning ? "bell.badge" : "bell")
                }
                .help(monitoringHelp)
                Button { env.activeSheet = .newConnection } label: {
                    Label("New Connection", systemImage: "plus")
                }
                .help("New Connection (⌘N)")
                Button { showsInspector.toggle() } label: {
                    Label("Info", systemImage: "sidebar.right")
                }
                .help("Show or hide site details")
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

    private var monitoringHelp: String {
        let monitor = env.monitor
        guard !monitor.sites.isEmpty else { return "Monitoring of all servers (⇧⌘M)" }
        return "Monitoring (⇧⌘M): \(monitor.sites.count) sites, \(monitor.downCount) down, \(monitor.certificateIssueCount) SSL to renew"
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $group) {
            Section("Sites") {
                groupRow(.all, "All Sites", "square.grid.2x2", count: connections.count)
                groupRow(.favorites, "Favorites", "star", count: connections.filter(\.isFavorite).count)
                groupRow(.recent, "Recent", "clock", count: min(8, connections.filter { $0.lastConnected != nil }.count))
                groupRow(.production, "Production", "exclamationmark.shield", count: connections.filter(\.isProduction).count)
            }
            Section("Folders") {
                ForEach(folders) { folder in
                    groupRow(.folder(folder.id), folder.name, "folder",
                             count: connections.filter { $0.folder?.id == folder.id }.count)
                        .contextMenu {
                            Button("Delete Folder") { context.delete(folder); try? context.save() }
                        }
                }
                Button { isNamingFolder = true } label: {
                    Label("New Folder…", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }

    private func groupRow(_ value: SiteGroup, _ title: String, _ symbol: String, count: Int) -> some View {
        Label(title, systemImage: symbol)
            .badge(count)
            .tag(value)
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
        guard let id = selectedSite else { return nil }
        return connections.first { $0.id == id }
    }

    /// Servers of the selected group, after the search filter.
    private var shelfSites: [Connection] {
        let visible = filtered
        switch group ?? .all {
        case .all: return visible
        case .favorites: return visible.filter(\.isFavorite)
        case .recent:
            return Array(visible.filter { $0.lastConnected != nil }
                .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
                .prefix(8))
        case .production: return visible.filter(\.isProduction)
        case .folder(let id): return visible.filter { $0.folder?.id == id }
        }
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
        if selectedSite == id { selectedSite = nil }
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
