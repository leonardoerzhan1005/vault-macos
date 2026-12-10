import SwiftData
import SwiftUI
import VaultModels
import VaultStore

struct ConnectionDetailView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @Query private var keys: [SSHKeyRecord]
    let connection: Connection

    var body: some View {
        VStack(spacing: 0) {
            if connection.isProduction || connection.color != .none {
                Rectangle()
                    .fill(connection.isProduction ? Color.red : (connection.color.color ?? .clear))
                    .frame(height: 4)
                    .accessibilityHidden(true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    details
                    if !connection.notes.isEmpty {
                        GroupBox("Notes") {
                            Text(connection.notes)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
            }
        }
        .navigationTitle(connection.name)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(connection.color.color ?? .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(connection.name).font(.title2.weight(.semibold))
                Text(connection.address).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button("Edit") { env.activeSheet = .editConnection(connection.id) }
            Button {
                openWindow(id: "session", value: SessionRequest(connectionID: connection.id))
            } label: {
                Label("Connect", systemImage: "bolt.horizontal")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("o", modifiers: .command)
            .help("Open an SFTP session (⌘O)")
        }
    }

    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            row("Host", connection.host)
            row("Port", String(connection.port))
            row("User", connection.username)
            row("Authentication", authDescription)
            if let folder = connection.folder { row("Folder", folder.name) }
            if !connection.tags.isEmpty { row("Tags", connection.tags.joined(separator: ", ")) }
            if !connection.remoteStartPath.isEmpty { row("Remote folder", connection.remoteStartPath) }
            if !connection.localStartPath.isEmpty { row("Local folder", connection.localStartPath) }
            row("Last connected", connection.lastConnected?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
        }
    }

    private var authDescription: String {
        switch connection.authType {
        case .password: return "Password (in Keychain)"
        case .agent: return "SSH Agent"
        case .key:
            guard let keyRef = connection.keyRef, let key = keys.first(where: { $0.id == keyRef }) else {
                return "SSH Key (not selected)"
            }
            return "SSH Key “\(key.name)”"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled)
        }
    }
}
