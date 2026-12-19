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
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: Theme.spacing)],
                          spacing: Theme.spacing) {
                    InfoTile(title: "Host", value: connection.host, systemImage: "network")
                    InfoTile(title: "Port", value: String(connection.port), systemImage: "number")
                    InfoTile(title: "User", value: connection.username.isEmpty ? "—" : connection.username,
                             systemImage: "person.fill")
                    InfoTile(title: "Sign-in", value: authDescription, systemImage: authIcon,
                             tint: connection.authType == .password ? Theme.warning : Theme.success)
                    InfoTile(title: "Last connected",
                             value: connection.lastConnected?.formatted(date: .abbreviated, time: .shortened) ?? "Never",
                             systemImage: "clock.fill")
                    if let folder = connection.folder {
                        InfoTile(title: "Folder", value: folder.name, systemImage: "folder.fill")
                    }
                    if !connection.remoteStartPath.isEmpty {
                        InfoTile(title: "Remote folder", value: connection.remoteStartPath, systemImage: "externaldrive.fill.badge.wifi")
                    }
                    if !connection.localStartPath.isEmpty {
                        InfoTile(title: "Local folder", value: connection.localStartPath, systemImage: "laptopcomputer")
                    }
                }
                if !connection.tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(connection.tags, id: \.self) { Badge(text: $0) }
                    }
                }
                if !connection.notes.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Notes")
                        Text(connection.notes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .vaultCard()
                }
            }
            .padding(28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .navigationTitle(connection.name)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            IconTile(systemImage: "server.rack", tint: connection.color.color, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(connection.name).font(.system(size: 24, weight: .bold, design: .rounded))
                    if connection.isProduction { Badge(text: "PRODUCTION", color: Theme.danger, filled: true) }
                }
                Text(connection.address).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            Button("Edit") { env.activeSheet = .editConnection(connection.id) }
                .buttonStyle(.vaultSoft)
            Button {
                openWindow(id: "session", value: SessionRequest(connectionID: connection.id))
            } label: {
                Label("Connect", systemImage: "bolt.fill")
            }
            .buttonStyle(.vaultPrimaryLarge)
            .keyboardShortcut("o", modifiers: .command)
            .help("Open an SFTP session (⌘O)")
        }
        .vaultCard(padding: 24)
        .overlay(alignment: .top) {
            if connection.isProduction {
                UnevenRoundedRectangle(topLeadingRadius: Theme.cardRadius, topTrailingRadius: Theme.cardRadius,
                                       style: .continuous)
                    .fill(Theme.danger)
                    .frame(height: 5)
                    .accessibilityHidden(true)
            }
        }
    }

    private var authIcon: String {
        switch connection.authType {
        case .password: "lock.fill"
        case .agent: "person.badge.key.fill"
        case .key: "key.fill"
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
}

/// One labelled value as a small card.
private struct InfoTile: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemImage: systemImage, tint: tint, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold)).lineLimit(2).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .vaultCard(padding: 14)
        .accessibilityElement(children: .combine)
    }
}
