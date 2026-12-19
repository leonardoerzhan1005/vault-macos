import SwiftData
import SwiftUI
import VaultModels
import VaultStore

/// Home screen shown when no server is selected: a hero gauge, quick stats and recent servers as cards.
struct DashboardView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.openWindow) private var openWindow
    @Query(sort: \Connection.name) private var connections: [Connection]
    @Query private var keys: [SSHKeyRecord]
    let onSelect: (Connection) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                hero
                stats
                if !recent.isEmpty {
                    SectionTitle("Recent servers")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: Theme.spacing)],
                              spacing: Theme.spacing) {
                        ForEach(recent) { connection in
                            ServerCard(connection: connection,
                                       onOpen: { onSelect(connection) },
                                       onConnect: { connect(connection) })
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.canvas)
        .navigationTitle("Dashboard")
    }

    // MARK: Hero

    private var hero: some View {
        HStack(spacing: 36) {
            HeroRing(progress: keyAuthShare) {
                VStack(spacing: 2) {
                    Text(connections.isEmpty ? "–" : "\(Int((keyAuthShare * 100).rounded()))%")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("key-based sign-in")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(headline)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                Text(subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if let last = recent.first {
                        Button { connect(last) } label: {
                            Label("Connect to \(last.name)", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.vaultPrimaryLarge)
                    } else {
                        Button { env.activeSheet = .newConnection } label: {
                            Label("Add a Server", systemImage: "plus")
                        }
                        .buttonStyle(.vaultPrimaryLarge)
                    }
                    Button("Import SSH Config…") { env.activeSheet = .importSSHConfig }
                        .buttonStyle(.vaultSoft)
                }
                .padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .vaultCard(padding: 28)
    }

    private var headline: String {
        if connections.isEmpty { return "Welcome to Vault" }
        return keyAuthShare >= 1 ? "Your vault is in great shape" : "Your vault is ready"
    }

    private var subheadline: String {
        if connections.isEmpty { return "Add your first server or import hosts from ~/.ssh/config." }
        let passwords = connections.filter { $0.authType == .password }.count
        if passwords == 0 { return "Every server signs in with a key or the SSH agent. Passwords stay locked in the Keychain." }
        return "\(passwords) of \(connections.count) servers still sign in with a password. Switch them to a key for faster, safer sign-in."
    }

    private var keyAuthShare: Double {
        guard !connections.isEmpty else { return 0 }
        return Double(connections.filter { $0.authType != .password }.count) / Double(connections.count)
    }

    // MARK: Stats

    private var stats: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: Theme.spacing)], spacing: Theme.spacing) {
            StatTile(title: "Servers", value: "\(connections.count)", systemImage: "server.rack")
            StatTile(title: "Favorites", value: "\(connections.filter(\.isFavorite).count)",
                     systemImage: "star.fill", tint: Theme.warning)
            StatTile(title: "SSH keys", value: "\(keys.count)", systemImage: "key.fill", tint: Theme.success)
            StatTile(title: "Production", value: "\(connections.filter(\.isProduction).count)",
                     systemImage: "exclamationmark.shield.fill", tint: Theme.danger)
        }
    }

    // MARK: Data

    private var recent: [Connection] {
        let used = connections.filter { $0.lastConnected != nil }
            .sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
        let rest = connections.filter { $0.lastConnected == nil && $0.isFavorite }
        return Array((used + rest).prefix(6))
    }

    private func connect(_ connection: Connection) {
        openWindow(id: "session", value: SessionRequest(connectionID: connection.id))
    }
}

/// A server as a card: tinted icon tile, name, address, badges and a Connect button.
struct ServerCard: View {
    let connection: Connection
    let onOpen: () -> Void
    let onConnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                IconTile(systemImage: "server.rack", tint: connection.color.color, size: 40)
                Spacer()
                if connection.isProduction { Badge(text: "PROD", color: Theme.danger, filled: true) }
                if connection.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(Theme.warning).accessibilityLabel("Favorite")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(connection.name).font(.headline).lineLimit(1)
                Text(connection.address).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack {
                Text(lastConnectedText).font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("Connect", action: onConnect).buttonStyle(.vaultPrimary)
            }
        }
        .vaultCard(padding: 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }

    private var lastConnectedText: String {
        guard let date = connection.lastConnected else { return "Never connected" }
        return date.formatted(.relative(presentation: .named))
    }
}
