import SwiftUI
import VaultStore

/// The sites shelf: every server as a paper card on a dark backdrop, with a classic
/// bottom bar (Add Site…, actions, card size).
struct SitesGrid<CardMenu: View>: View {
    let connections: [Connection]
    @Binding var selection: UUID?
    let onOpen: (Connection) -> Void
    let onAdd: () -> Void
    @ViewBuilder let cardMenu: (Connection) -> CardMenu

    @AppStorage("siteCardWidth") private var cardWidth = 140.0

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth + 36), spacing: 14)], spacing: 18) {
                    ForEach(connections) { connection in
                        SiteCard(connection: connection, isSelected: selection == connection.id, width: cardWidth)
                            .onTapGesture(count: 2) { onOpen(connection) }
                            .simultaneousGesture(TapGesture().onEnded { selection = connection.id })
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { onOpen(connection) }
                            .contextMenu { cardMenu(connection) }
                            .help("Double-click to connect")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 22)
                // The grid must never push its minimum width up to the split view.
                .frame(minWidth: 0, maxWidth: .infinity)
            }
            .background {
                ZStack {
                    Classic.shelfGradient
                    RadialGradient(colors: [.white.opacity(0.08), .clear], center: .top, startRadius: 10, endRadius: 600)
                }
            }
            .onTapGesture { selection = nil }
            .overlay {
                if connections.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 40))
                        Text("No sites here yet").font(.title3.weight(.semibold))
                        Button("Add Site…", action: onAdd)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            ClassicBar(height: 32) {
                Button(action: onAdd) {
                    Text("Add Site…").padding(.horizontal, 6)
                }
                .controlSize(.small)
                Spacer()
                Image(systemName: "rectangle.grid.3x2").font(.system(size: 9))
                Slider(value: $cardWidth, in: 100...220)
                    .controlSize(.mini)
                    .frame(width: 110)
                    .accessibilityLabel("Card size")
                Image(systemName: "rectangle.grid.2x2").font(.system(size: 12))
            }
        }
    }
}
