import AppKit
import SwiftUI

/// Vault's visual language: soft canvas, large rounded cards, one bright gradient accent.
/// Every value lives here so the look can be tuned in one place.
enum Theme {
    // MARK: Colors

    /// Primary accent gradient (violet → blue) used for hero rings, icon tiles and primary buttons.
    static let accentStart = Color(red: 0.49, green: 0.36, blue: 0.98)
    static let accentEnd = Color(red: 0.24, green: 0.56, blue: 1.00)
    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let success = Color(red: 0.20, green: 0.78, blue: 0.55)
    static let warning = Color(red: 1.00, green: 0.62, blue: 0.22)
    static let danger = Color(red: 0.96, green: 0.30, blue: 0.36)

    /// Window canvas behind the cards: slightly tinted, adapts to dark mode.
    static let canvas = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.09, green: 0.09, blue: 0.12, alpha: 1)
            : NSColor(red: 0.955, green: 0.958, blue: 0.985, alpha: 1)
    })

    /// Card surface.
    static let card = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.14, green: 0.14, blue: 0.18, alpha: 1)
            : NSColor.white
    })

    static let cardStroke = Color.primary.opacity(0.06)

    // MARK: Metrics

    static let cardRadius: CGFloat = 18
    static let tileRadius: CGFloat = 12
    static let spacing: CGFloat = 16
}

// MARK: - Card

struct CardBackground: ViewModifier {
    var padding: CGFloat = 20

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(Theme.cardStroke))
            .shadow(color: .black.opacity(0.05), radius: 14, y: 6)
    }
}

extension View {
    /// Wraps content in a white rounded card with a soft shadow.
    func vaultCard(padding: CGFloat = 20) -> some View { modifier(CardBackground(padding: padding)) }
}

// MARK: - Icon tile

/// Rounded square with a gradient fill and a white SF Symbol, used as the leading icon of cards and rows.
struct IconTile: View {
    let systemImage: String
    var tint: Color? = nil
    var size: CGFloat = 36

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(fill)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white))
            .accessibilityHidden(true)
    }

    private var fill: AnyShapeStyle {
        if let tint {
            AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .top, endPoint: .bottom))
        } else {
            AnyShapeStyle(Theme.accentGradient)
        }
    }
}

// MARK: - Buttons

/// Large pill with the accent gradient, for the one main action on a screen.
struct GradientButtonStyle: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(large ? .headline : .callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? 28 : 16)
            .padding(.vertical, large ? 12 : 7)
            .background(Theme.accentGradient, in: Capsule())
            .shadow(color: Theme.accentStart.opacity(configuration.isPressed ? 0.15 : 0.35), radius: 10, y: 4)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .contentShape(Capsule())
    }
}

/// Quiet pill for secondary actions next to a gradient button.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(Theme.accentStart)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Theme.accentStart.opacity(configuration.isPressed ? 0.18 : 0.10), in: Capsule())
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == GradientButtonStyle {
    static var vaultPrimary: GradientButtonStyle { GradientButtonStyle() }
    static var vaultPrimaryLarge: GradientButtonStyle { GradientButtonStyle(large: true) }
}

extension ButtonStyle where Self == SoftButtonStyle {
    static var vaultSoft: SoftButtonStyle { SoftButtonStyle() }
}

// MARK: - Hero ring

/// The big circular gauge from the dashboard and lock screen: a track, a gradient arc and content in the middle.
struct HeroRing<Content: View>: View {
    var progress: Double
    var diameter: CGFloat = 200
    var lineWidth: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.accentStart.opacity(0.06))
                .padding(lineWidth * 1.6)
            Circle()
                .stroke(Theme.accentStart.opacity(0.12), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(progress, 1)))
                .stroke(
                    AngularGradient(colors: [Theme.accentEnd, Theme.accentStart, Theme.accentEnd], center: .center),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: Theme.accentStart.opacity(0.35), radius: 8)
            content
        }
        .frame(width: diameter, height: diameter)
        .padding(lineWidth / 2)
    }
}

// MARK: - Stat tile

/// Small card with an icon tile, a big number and a caption.
struct StatTile: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemImage: systemImage, tint: tint, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).font(.title2.weight(.bold)).monospacedDigit()
                Text(title).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .vaultCard(padding: 16)
        .accessibilityElement(children: .combine)
    }
}

/// Uppercase section title used above groups of cards.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Capsule badge, e.g. "PROD" or "Connected".
struct Badge: View {
    let text: String
    var color: Color = Theme.accentStart
    var filled = false

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(filled ? .white : color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(filled ? color : color.opacity(0.14), in: Capsule())
    }
}
