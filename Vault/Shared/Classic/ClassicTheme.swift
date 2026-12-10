import AppKit
import SwiftUI

/// Vault's "classic Mac" look: brushed gray bars, glossy blue for the current item,
/// a dark shelf for sites and documents. All drawn in code (no bitmap assets), and every
/// color has a dark-mode variant.
enum Classic {
    // MARK: Colors

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func gray(_ white: CGFloat) -> NSColor { NSColor(white: white, alpha: 1) }

    /// Light chrome bars (path bar, bottom bar).
    static let barTop = dynamic(light: gray(0.97), dark: gray(0.28))
    static let barBottom = dynamic(light: gray(0.84), dark: gray(0.20))
    static let barLine = dynamic(light: gray(0.62), dark: gray(0.08))
    static let barText = dynamic(light: gray(0.15), dark: gray(0.88))

    /// The dark shelf at the top of a window and behind the sites grid.
    static let shelfTop = Color(nsColor: gray(0.42))
    static let shelfBottom = Color(nsColor: gray(0.27))

    /// Glossy blue of the current crumb / selected tile.
    static let blueTop = Color(red: 0.45, green: 0.72, blue: 0.98)
    static let blueBottom = Color(red: 0.16, green: 0.49, blue: 0.93)

    /// Icon strip of the sidebar.
    static let stripTop = Color(nsColor: gray(0.36))
    static let stripBottom = Color(nsColor: gray(0.22))

    static var barGradient: LinearGradient {
        LinearGradient(colors: [barTop, barBottom], startPoint: .top, endPoint: .bottom)
    }

    static var blueGradient: LinearGradient {
        LinearGradient(colors: [blueTop, blueBottom], startPoint: .top, endPoint: .bottom)
    }

    static var shelfGradient: LinearGradient {
        LinearGradient(colors: [shelfTop, shelfBottom], startPoint: .top, endPoint: .bottom)
    }

    static var stripGradient: LinearGradient {
        LinearGradient(colors: [stripTop, stripBottom], startPoint: .top, endPoint: .bottom)
    }
}

/// A light gray bar with a hairline above and below, like the classic path and status bars.
struct ClassicBar<Content: View>: View {
    var height: CGFloat = 26
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.horizontal, 6)
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background(Classic.barGradient)
            .overlay(alignment: .top) { Rectangle().fill(Classic.barLine.opacity(0.5)).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(Classic.barLine).frame(height: 1) }
            .foregroundStyle(Classic.barText)
            .font(.system(size: 12))
    }
}

/// Small borderless bar button: icon plus optional title, darkening when pressed.
struct ClassicBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.black.opacity(configuration.isPressed ? 0.15 : 0))
            )
            .contentShape(Rectangle())
    }
}

/// Crumb outline: flat left edge for the first crumb, a notch for the others, and an
/// arrow point on the right.
struct ChevronShape: Shape {
    var notched: Bool
    var arrow: CGFloat = 8

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - arrow, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - arrow, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        if notched { path.addLine(to: CGPoint(x: rect.minX + arrow, y: rect.midY)) }
        path.closeSubpath()
        return path
    }
}
