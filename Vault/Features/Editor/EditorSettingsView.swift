import SwiftUI
import VaultSyntax

/// Settings → Editor: theme with a live sample, font size, indentation, wrapping.
struct EditorSettingsView: View {
    @AppStorage(EditorTheme.storageKey) private var themeID = EditorTheme.paper.id
    @AppStorage(EditorPreferences.fontSizeKey) private var fontSize = 13.0
    @AppStorage(EditorPreferences.wrapKey) private var wrapLines = false
    @AppStorage(EditorPreferences.highlightLineKey) private var highlightLine = true
    @AppStorage(EditorPreferences.tabWidthKey) private var tabWidth = 4
    @AppStorage(EditorPreferences.spacesKey) private var useSpaces = true

    private static let sample = """
    <!-- Sample -->
    <a href="/sites" class="button">Sites &amp; files</a>
    <style>
      .button { color: #0a84ff; padding: 4px 8px; }
    </style>
    <script>
      const count = 42; // files
      upload("index.html", { retry: true });
    </script>
    """

    var body: some View {
        Form {
            Picker("Theme", selection: $themeID) {
                ForEach(EditorTheme.all) { Text($0.name).tag($0.id) }
            }
            preview
            Stepper("Font size: \(Int(fontSize)) pt", value: $fontSize, in: 9...32)
            Picker("Indent with", selection: $useSpaces) {
                Text("Spaces").tag(true)
                Text("Tabs").tag(false)
            }
            Picker("Tab width", selection: $tabWidth) {
                ForEach([2, 4, 8], id: \.self) { Text("\($0)").tag($0) }
            }
            Toggle("Wrap long lines", isOn: $wrapLines)
            Toggle("Highlight the current line", isOn: $highlightLine)
        }
        .formStyle(.grouped)
    }

    private var preview: some View {
        let theme = EditorTheme.named(themeID)
        return Text(Self.colored(Self.sample, theme: theme, size: fontSize))
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: theme.background))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Theme preview")
    }

    static func colored(_ code: String, theme: EditorTheme, size: Double) -> AttributedString {
        let result = NSMutableAttributedString(string: code, attributes: [
            .font: EditorPreferences.font(size: min(size, 15)), .foregroundColor: theme.text,
        ])
        for token in SyntaxHighlighter.tokens(in: code, language: .html) {
            result.addAttribute(.foregroundColor, value: theme.color(for: token.kind), range: token.range)
        }
        return (try? AttributedString(result, including: \.appKit)) ?? AttributedString(code)
    }
}
