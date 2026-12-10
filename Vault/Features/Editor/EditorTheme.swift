import AppKit
import SwiftUI
import VaultSyntax

/// Color scheme of the code editor. All themes are Vault's own; pick one in
/// Settings → Editor.
struct EditorTheme: Identifiable, Hashable, @unchecked Sendable {  // NSColor is immutable
    let id: String
    let name: String
    let isDark: Bool
    let background: NSColor
    let text: NSColor
    let currentLine: NSColor
    let selection: NSColor
    let cursor: NSColor
    let gutterBackground: NSColor
    let gutterText: NSColor
    let colors: [SyntaxKind: NSColor]

    func color(for kind: SyntaxKind) -> NSColor { colors[kind] ?? text }

    static func == (a: EditorTheme, b: EditorTheme) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let storageKey = "editorTheme"

    static func named(_ id: String) -> EditorTheme {
        all.first { $0.id == id } ?? paper
    }

    static let all: [EditorTheme] = [paper, midnight, chalkboard, ember]

    private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }

    /// Light, like a classic Mac text editor: white page, blue tags, purple keywords.
    static let paper = EditorTheme(
        id: "paper", name: "Paper", isDark: false,
        background: hex(0xFFFFFF), text: hex(0x1F1F24), currentLine: hex(0xEEF4FF),
        selection: hex(0xB5D5FF), cursor: hex(0x1F1F24),
        gutterBackground: hex(0xF3F3F3), gutterText: hex(0x9A9AA0),
        colors: [
            .keyword: hex(0x9B2393), .string: hex(0xC41A16), .comment: hex(0x5D7A3E),
            .number: hex(0x1C00CF), .constant: hex(0x1C00CF), .type: hex(0x3F6E74),
            .function: hex(0x326D74), .variable: hex(0x7A4A00), .property: hex(0x2C6CB0),
            .tag: hex(0x0B4FA8), .attribute: hex(0x8A5A00), .entity: hex(0xAD3DA4),
            .meta: hex(0x643820), .heading: hex(0x0B4FA8), .emphasis: hex(0x9B2393), .link: hex(0x2C6CB0),
        ])

    /// Deep navy with soft pastel code.
    static let midnight = EditorTheme(
        id: "midnight", name: "Midnight", isDark: true,
        background: hex(0x1B2433), text: hex(0xDCE3EC), currentLine: hex(0x232E40),
        selection: hex(0x35507A), cursor: hex(0xF5F7FA),
        gutterBackground: hex(0x172030), gutterText: hex(0x5D6B80),
        colors: [
            .keyword: hex(0xF07EB0), .string: hex(0xF29E74), .comment: hex(0x6F8299),
            .number: hex(0xC9A0FF), .constant: hex(0xC9A0FF), .type: hex(0x7FD8E8),
            .function: hex(0x8FC8FF), .variable: hex(0xFFD580), .property: hex(0x9BD7A5),
            .tag: hex(0x6CB6FF), .attribute: hex(0xB4D88B), .entity: hex(0xF07EB0),
            .meta: hex(0x9AA7B8), .heading: hex(0x6CB6FF), .emphasis: hex(0xF07EB0), .link: hex(0x8FC8FF),
        ])

    /// Green-black board with chalky colors.
    static let chalkboard = EditorTheme(
        id: "chalkboard", name: "Chalkboard", isDark: true,
        background: hex(0x26302B), text: hex(0xE6E8E1), currentLine: hex(0x2F3A34),
        selection: hex(0x4A5E52), cursor: hex(0xFFFFFF),
        gutterBackground: hex(0x212A25), gutterText: hex(0x6E7D73),
        colors: [
            .keyword: hex(0xF4D35E), .string: hex(0x9FE3A4), .comment: hex(0x7D8F83),
            .number: hex(0xF7A072), .constant: hex(0xF7A072), .type: hex(0x8ED1FC),
            .function: hex(0xB8E0FF), .variable: hex(0xFFB3C1), .property: hex(0xA7D3C8),
            .tag: hex(0x8ED1FC), .attribute: hex(0xF4D35E), .entity: hex(0xFFB3C1),
            .meta: hex(0xA0ABA4), .heading: hex(0xF4D35E), .emphasis: hex(0xFFB3C1), .link: hex(0x8ED1FC),
        ])

    /// Warm dark charcoal.
    static let ember = EditorTheme(
        id: "ember", name: "Ember", isDark: true,
        background: hex(0x232120), text: hex(0xE8E2DA), currentLine: hex(0x2E2B29),
        selection: hex(0x534A42), cursor: hex(0xFFB86B),
        gutterBackground: hex(0x1E1C1B), gutterText: hex(0x6E6862),
        colors: [
            .keyword: hex(0xFF8F66), .string: hex(0xC3D98B), .comment: hex(0x7E766E),
            .number: hex(0xE6B3FF), .constant: hex(0xE6B3FF), .type: hex(0xFFD27F),
            .function: hex(0x7FC4E6), .variable: hex(0xFFB86B), .property: hex(0x9CCFC4),
            .tag: hex(0xFF8F66), .attribute: hex(0xFFD27F), .entity: hex(0xE6B3FF),
            .meta: hex(0xA39A90), .heading: hex(0xFF8F66), .emphasis: hex(0xFFB86B), .link: hex(0x7FC4E6),
        ])
}

/// Editor preferences (Settings → Editor), shared by every editor window.
enum EditorPreferences {
    static let fontSizeKey = "editorFontSize"
    static let wrapKey = "editorWrapLines"
    static let tabWidthKey = "editorTabWidth"
    static let spacesKey = "editorUseSpaces"
    static let highlightLineKey = "editorHighlightLine"

    static var fontSize: CGFloat {
        let value = UserDefaults.standard.double(forKey: fontSizeKey)
        return value >= 8 ? value : 13
    }
    static var wrapLines: Bool { UserDefaults.standard.object(forKey: wrapKey) as? Bool ?? false }
    static var tabWidth: Int {
        let value = UserDefaults.standard.integer(forKey: tabWidthKey)
        return value > 0 ? value : 4
    }
    static var useSpaces: Bool { UserDefaults.standard.object(forKey: spacesKey) as? Bool ?? true }
    static var highlightLine: Bool { UserDefaults.standard.object(forKey: highlightLineKey) as? Bool ?? true }
    static var theme: EditorTheme { .named(UserDefaults.standard.string(forKey: EditorTheme.storageKey) ?? "paper") }
    static var indentUnit: String { useSpaces ? String(repeating: " ", count: tabWidth) : "\t" }

    static func font(size: CGFloat = fontSize) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
