import SwiftUI
import VaultModels

extension ColorTag {
    var color: Color? {
        switch self {
        case .none: nil
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        }
    }
}

/// Small colored dot used in lists and pickers.
struct ColorDot: View {
    let tag: ColorTag
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(tag.color ?? Color.secondary.opacity(0.25))
            .frame(width: size, height: size)
            .accessibilityLabel(tag == .none ? "No color" : "\(tag.title) label")
    }
}
