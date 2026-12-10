import SwiftUI
import VaultModels
import VaultSyntax

/// A document in the session window: path bar, code, and a classic status bar.
struct EditorView: View {
    let document: EditorDocument
    let model: SessionModel
    @AppStorage(EditorTheme.storageKey) private var themeID = EditorTheme.paper.id
    @AppStorage(EditorPreferences.fontSizeKey) private var fontSize = 13.0
    @AppStorage(EditorPreferences.wrapKey) private var wrapLines = false
    @AppStorage(EditorPreferences.highlightLineKey) private var highlightLine = true
    @AppStorage(EditorPreferences.tabWidthKey) private var tabWidth = 4
    @AppStorage(EditorPreferences.spacesKey) private var useSpaces = true

    var body: some View {
        VStack(spacing: 0) {
            ClassicPathBar(path: document.path, rootTitle: document.isLocal ? nil : model.target.name) { crumb in
                if crumb != document.path { model.showFiles(at: crumb, local: document.isLocal) }
            } trailing: {
                languageMenu
                Button { model.saveDocument(document) } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(ClassicBarButtonStyle())
                .disabled(!document.isDirty || document.state != .ready)
                .help("Save to \(document.isLocal ? "this Mac" : model.target.name) (⌘S)")
            }
            content
            statusBar
        }
    }

    @ViewBuilder
    private var content: some View {
        switch document.state {
        case .loading:
            ProgressView("Opening \(document.name)…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can’t open “\(document.name)”", systemImage: "doc.questionmark")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { Task { await document.load() } }
                Button("Close") { model.closeDocument(document) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready, .saving:
            CodeEditorView(
                document: document, theme: .named(themeID), fontSize: fontSize, wrapLines: wrapLines,
                highlightLine: highlightLine, indentUnit: useSpaces ? String(repeating: " ", count: tabWidth) : "\t",
                tabWidth: tabWidth)
                .id(document.id)
        }
    }

    private var languageMenu: some View {
        Menu {
            Picker("Syntax", selection: Binding(get: { document.language }, set: { document.language = $0 })) {
                ForEach(SyntaxLanguage.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(document.language.title).font(.system(size: 11))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Syntax coloring")
    }

    private var statusBar: some View {
        ClassicBar(height: 24) {
            Menu {
                Picker("Theme", selection: $themeID) {
                    ForEach(EditorTheme.all) { Text($0.name).tag($0.id) }
                }
                Divider()
                Toggle("Wrap Lines", isOn: $wrapLines)
                Toggle("Highlight Current Line", isOn: $highlightLine)
                Divider()
                Button("Bigger Text") { fontSize = min(fontSize + 1, 32) }
                Button("Smaller Text") { fontSize = max(fontSize - 1, 9) }
                Button("Actual Size") { fontSize = 13 }
            } label: {
                Image(systemName: "gearshape.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.visible)
            .fixedSize()
            .help("Editor settings")
            Text(saveStatus)
                .foregroundStyle(document.saveError == nil ? Color.secondary : Color.red)
                .lineLimit(1)
                .help(document.saveError ?? saveStatus)
            Spacer()
            Text("\(document.caretLine):\(document.caretColumn)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .help("Line \(document.caretLine), column \(document.caretColumn) of \(document.lineCount) lines")
        }
    }

    private var saveStatus: String {
        if document.state == .saving { return "Saving…" }
        if let error = document.saveError { return "Not saved: \(error)" }
        if document.isDirty { return "Edited" }
        if let saved = document.lastSaved { return "Saved at \(saved.formatted(date: .omitted, time: .shortened))" }
        return document.isLocal ? "This Mac" : "On \(model.target.name)"
    }
}
