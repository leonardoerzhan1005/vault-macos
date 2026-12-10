import SwiftUI
import VaultStore

struct ConnectionRow: View {
    let connection: Connection

    var body: some View {
        HStack(spacing: 8) {
            ColorDot(tag: connection.color)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(connection.name).lineLimit(1)
                    if connection.isProduction {
                        Text("PROD")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(.red, in: RoundedRectangle(cornerRadius: 3))
                            .accessibilityLabel("Production")
                    }
                }
                Text(connection.address)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
