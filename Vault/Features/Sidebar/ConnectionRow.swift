import SwiftUI
import VaultStore

struct ConnectionRow: View {
    let connection: Connection

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemImage: "server.rack", tint: connection.color.color, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(connection.name).font(.body.weight(.medium)).lineLimit(1)
                    if connection.isProduction {
                        Badge(text: "PROD", color: Theme.danger, filled: true)
                            .accessibilityLabel("Production")
                    }
                }
                Text(connection.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
