import AppKit
import SwiftUI
import VaultModels

/// Breadcrumbs as joined arrows: gray crumbs for the parents, a glossy blue arrow for the
/// folder (or file) you are in. Click a crumb to go there.
struct ClassicPathBar<Trailing: View>: View {
    let path: RemotePath
    /// Shown before the root crumb (e.g. "web-1" or "This Mac").
    var rootTitle: String?
    let onSelect: (RemotePath) -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ClassicBar(height: 24) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: -6) {
                        ForEach(Array(path.ancestry.enumerated()), id: \.element) { index, crumb in
                            crumbView(crumb, isFirst: index == 0, isCurrent: crumb == path)
                                .id(crumb)
                                .zIndex(Double(path.ancestry.count - index))
                        }
                    }
                    .padding(.leading, 2)
                }
                .onChange(of: path) { _, new in proxy.scrollTo(new, anchor: .trailing) }
                .onAppear { proxy.scrollTo(path, anchor: .trailing) }
            }
            trailing
        }
        .contextMenu {
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path.string, forType: .string)
            }
        }
    }

    private func title(for crumb: RemotePath) -> String {
        if crumb.isRoot { return rootTitle ?? "/" }
        return crumb.lastComponent
    }

    @ViewBuilder
    private func crumbView(_ crumb: RemotePath, isFirst: Bool, isCurrent: Bool) -> some View {
        let shape = ChevronShape(notched: !isFirst)
        Button { onSelect(crumb) } label: {
            HStack(spacing: 4) {
                if isFirst {
                    Image(systemName: rootTitle == nil ? "externaldrive" : "server.rack")
                        .font(.system(size: 10))
                }
                Text(title(for: crumb)).lineLimit(1)
            }
            .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
            .padding(.leading, isFirst ? 8 : 14)
            .padding(.trailing, 14)
            .frame(height: 22)
            .foregroundStyle(isCurrent ? Color.white : Classic.barText)
            .background {
                if isCurrent {
                    shape.fill(Classic.blueGradient)
                        .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
                } else {
                    shape.fill(Classic.barGradient)
                }
            }
            .overlay { shape.stroke(Classic.barLine.opacity(isCurrent ? 0.6 : 0.45), lineWidth: 0.7) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(crumb.isRoot ? "Root folder" : crumb.lastComponent)
    }
}
