import AppKit
import SwiftUI
import VaultSyntax

/// SwiftUI wrapper of the code text view for one document.
struct CodeEditorView: NSViewRepresentable {
    let document: EditorDocument
    var theme: EditorTheme
    var fontSize: CGFloat
    var wrapLines: Bool
    var highlightLine: Bool
    var indentUnit: String
    var tabWidth: Int

    func makeCoordinator() -> Coordinator {
        if let existing = document.editorCoordinator as? Coordinator { return existing }
        let coordinator = Coordinator(document: document)
        document.editorCoordinator = coordinator
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        // Coming back to a document: reuse its text view (text, caret, scroll, undo intact).
        if let scroll = context.coordinator.scrollView {
            context.coordinator.colorizer?.refresh()
            return scroll
        }
        // Explicit TextKit 1 stack: layout manager for the gutter and temporary attributes.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)

        let textView = CodeTextView(frame: .zero, textContainer: container)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFontPanel = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.setAccessibilityLabel(document.name)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = textView
        let ruler = LineNumberRuler(textView: textView, scrollView: scroll)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        let coordinator = context.coordinator
        coordinator.scrollView = scroll
        coordinator.textView = textView
        coordinator.ruler = ruler
        coordinator.colorizer = SyntaxColorizer(textView: textView, language: document.language, theme: theme)

        // Load the text without creating an undo step or marking the document edited.
        coordinator.isLoading = true
        textView.string = document.loadedText
        textView.lineIndex = LineIndex(storage.mutableString)
        coordinator.isLoading = false
        storage.delegate = coordinator
        textView.delegate = coordinator
        document.textView = textView
        document.lineCount = textView.lineIndex.lineCount

        apply(to: textView, scroll: scroll, ruler: ruler, coordinator: coordinator, force: true)
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        Task { @MainActor in textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let textView = coordinator.textView, let ruler = coordinator.ruler else { return }
        apply(to: textView, scroll: scroll, ruler: ruler, coordinator: coordinator, force: false)
    }


    /// Pushes settings (theme, font, wrapping) into the views when they change.
    private func apply(to textView: CodeTextView, scroll: NSScrollView, ruler: LineNumberRuler, coordinator: Coordinator, force: Bool) {
        let settings = Coordinator.Settings(themeID: theme.id, fontSize: fontSize, wrapLines: wrapLines,
                                            highlightLine: highlightLine, indentUnit: indentUnit, tabWidth: tabWidth,
                                            language: document.language)
        guard force || settings != coordinator.applied else { return }
        let previous = coordinator.applied
        coordinator.applied = settings

        let font = EditorPreferences.font(size: fontSize)
        textView.font = font
        textView.textColor = theme.text
        textView.backgroundColor = theme.background
        textView.insertionPointColor = theme.cursor
        textView.selectedTextAttributes = [.backgroundColor: theme.selection]
        textView.typingAttributes = [.font: font, .foregroundColor: theme.text, .paragraphStyle: Self.paragraphStyle(font: font, tabWidth: tabWidth)]
        if let storage = textView.textStorage, storage.length > 0 {
            let all = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.addAttributes([.font: font, .foregroundColor: theme.text,
                                   .paragraphStyle: Self.paragraphStyle(font: font, tabWidth: tabWidth)], range: all)
            storage.endEditing()
        }
        textView.currentLineColor = theme.currentLine
        textView.highlightsCurrentLine = highlightLine
        textView.indentUnit = indentUnit
        textView.tabWidth = tabWidth
        textView.language = document.language
        scroll.backgroundColor = theme.background
        scroll.scrollerKnobStyle = theme.isDark ? .light : .dark
        ruler.gutterColor = theme.gutterBackground
        ruler.numberColor = theme.gutterText
        ruler.updateThickness()
        ruler.needsDisplay = true

        if force || previous?.wrapLines != wrapLines {
            let container = textView.textContainer
            if wrapLines {
                scroll.hasHorizontalScroller = false
                textView.isHorizontallyResizable = false
                container?.widthTracksTextView = true
                container?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
                textView.frame.size.width = scroll.contentSize.width
            } else {
                scroll.hasHorizontalScroller = true
                textView.isHorizontallyResizable = true
                container?.widthTracksTextView = false
                container?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            }
        }

        if let colorizer = coordinator.colorizer {
            colorizer.theme = theme
            colorizer.language = document.language
            colorizer.refresh()
        }
    }

    private static func paragraphStyle(font: NSFont, tabWidth: Int) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        style.defaultTabInterval = space * CGFloat(tabWidth)
        style.tabStops = []
        return style
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        struct Settings: Equatable {
            var themeID: String
            var fontSize: CGFloat
            var wrapLines: Bool
            var highlightLine: Bool
            var indentUnit: String
            var tabWidth: Int
            var language: SyntaxLanguage
        }

        /// Owned by the document (which keeps this coordinator), hence unowned.
        unowned let document: EditorDocument
        /// Strong: the views live as long as the document is open.
        var scrollView: NSScrollView?
        var textView: CodeTextView?
        var ruler: LineNumberRuler?
        var colorizer: SyntaxColorizer?
        var applied: Settings?
        var isLoading = false

        init(document: EditorDocument) {
            self.document = document
        }

        nonisolated func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
            range editedRange: NSRange, changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                self.charactersEdited(range: editedRange, delta: delta)
            }
        }

        private func charactersEdited(range: NSRange, delta: Int) {
            guard let textView, let storage = textView.textStorage else { return }
            textView.lineIndex.update(editedRange: range, delta: delta, in: storage.mutableString)
            if document.lineCount != textView.lineIndex.lineCount {
                document.lineCount = textView.lineIndex.lineCount
                ruler?.updateThickness()
            }
            ruler?.needsDisplay = true
            if !isLoading {
                document.markEdited()
                colorizer?.textDidChange()
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { document.undoManager }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            let position = textView.lineIndex.position(of: textView.selectedRange().location)
            if document.caretLine != position.line { document.caretLine = position.line }
            if document.caretColumn != position.column { document.caretColumn = position.column }
        }
    }
}
