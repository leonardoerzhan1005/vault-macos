import AppKit
import VaultSyntax

/// The editing surface: a plain-text NSTextView (TextKit 1, for a line-number gutter and
/// fast temporary-attribute coloring) with code-editor keys.
final class CodeTextView: NSTextView {
    var language: SyntaxLanguage = .plain
    var indentUnit = "    "
    var tabWidth = 4
    var highlightsCurrentLine = true { didSet { needsDisplay = true } }
    var currentLineColor = NSColor.clear { didSet { needsDisplay = true } }
    /// Kept in sync by the editor's coordinator on every edit.
    var lineIndex = LineIndex("")

    // MARK: Keys

    override func insertNewline(_ sender: Any?) {
        let text = string as NSString
        let caret = selectedRange().location
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: caret - lineStart))
        insertText(TextEditing.newline(after: Substring(before), language: language, indentUnit: indentUnit),
                   replacementRange: selectedRange())
    }

    override func insertTab(_ sender: Any?) {
        if spansLines { shiftRight(sender) } else { insertText(indentUnit, replacementRange: selectedRange()) }
    }

    override func insertBacktab(_ sender: Any?) { shiftLeft(sender) }

    private var spansLines: Bool {
        let range = selectedRange()
        return range.length > 0 && (string as NSString).substring(with: range).contains("\n")
    }

    @objc func shiftRight(_ sender: Any?) {
        transformSelectedLines { TextEditing.shift($0, right: true, indentUnit: self.indentUnit, tabWidth: self.tabWidth) }
    }

    @objc func shiftLeft(_ sender: Any?) {
        transformSelectedLines { TextEditing.shift($0, right: false, indentUnit: self.indentUnit, tabWidth: self.tabWidth) }
    }

    @objc func toggleComment(_ sender: Any?) {
        guard let token = language.lineComment else { NSSound.beep(); return }
        transformSelectedLines { TextEditing.toggleComment($0, token: token) }
    }

    /// Replaces the whole lines under the selection in one undoable step and keeps them selected.
    private func transformSelectedLines(_ transform: ([Substring]) -> [String]) {
        let text = string as NSString
        var range = text.lineRange(for: selectedRange())
        // Don't swallow the final newline, so the next line stays untouched.
        let block = text.substring(with: range)
        let hasTrailingNewline = block.hasSuffix("\n")
        if hasTrailingNewline { range.length -= 1 }
        let lines = text.substring(with: range).split(separator: "\n", omittingEmptySubsequences: false)
        let replacement = transform(lines).joined(separator: "\n")
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setSelectedRange(NSRange(location: range.location, length: (replacement as NSString).length))
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(toggleComment(_:)) { return language.lineComment != nil && isEditable }
        if item.action == #selector(shiftLeft(_:)) || item.action == #selector(shiftRight(_:)) { return isEditable }
        return super.validateUserInterfaceItem(item)
    }

    // MARK: Current line

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if highlightsCurrentLine { needsDisplay = true }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard highlightsCurrentLine, selectedRange().length == 0, let layoutManager, let textStorage else { return }
        let caret = selectedRange().location
        var line: NSRect
        if caret >= textStorage.length {
            // After a final newline (or in an empty file) the caret sits on the extra line.
            line = layoutManager.extraLineFragmentRect
            if line.isEmpty, textStorage.length > 0 {
                line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: textStorage.length - 1), effectiveRange: nil)
            }
        } else {
            line = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: caret), effectiveRange: nil)
        }
        guard !line.isEmpty else { return }
        line.origin.x = 0
        line.size.width = bounds.width
        line.origin.y += textContainerOrigin.y
        guard line.intersects(rect) else { return }
        currentLineColor.setFill()
        line.fill()
    }
}

/// Line numbers next to the text, drawn only for the visible lines.
final class LineNumberRuler: NSRulerView {
    weak var codeView: CodeTextView?
    var numberColor = NSColor.secondaryLabelColor
    var gutterColor = NSColor.controlBackgroundColor

    init(textView: CodeTextView, scrollView: NSScrollView) {
        codeView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 40
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    /// Widens the gutter when the number of digits grows.
    func updateThickness() {
        guard let codeView else { return }
        let digits = max(3, String(codeView.lineIndex.lineCount).count)
        let width = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let thickness = ceil(CGFloat(digits) * width + 16)
        if abs(thickness - ruleThickness) > 0.5 { ruleThickness = thickness }
    }

    private var numberFont: NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: max(9, (codeView?.font?.pointSize ?? 13) - 2), weight: .regular)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        gutterColor.setFill()
        bounds.fill()
        numberColor.withAlphaComponent(0.25).setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()
        guard let textView = codeView, let layoutManager = textView.layoutManager,
              let container = textView.textContainer, let storage = textView.textStorage else { return }
        let index = textView.lineIndex
        let length = storage.length
        let glyphs = layoutManager.glyphRange(forBoundingRect: textView.visibleRect, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: numberColor]
        let originY = convert(NSPoint.zero, from: textView).y + textView.textContainerOrigin.y
        var line = index.line(containing: characters.location)
        while line < index.lineCount {
            let start = index.starts[line]
            if start > NSMaxRange(characters) { break }
            let fragment: NSRect
            if start >= length {
                fragment = layoutManager.extraLineFragmentRect
            } else {
                fragment = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: start), effectiveRange: nil)
            }
            if fragment.isEmpty { break }
            let label = "\(line + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            let y = originY + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: y), withAttributes: attributes)
            line += 1
        }
    }
}

/// Colors the text with temporary attributes (no undo entries, no layout changes) after a
/// short pause in typing. Tokenizing runs off the main thread.
@MainActor
final class SyntaxColorizer {
    weak var textView: NSTextView?
    var language: SyntaxLanguage
    var theme: EditorTheme
    private var generation = 0
    private var task: Task<Void, Never>?

    init(textView: NSTextView, language: SyntaxLanguage, theme: EditorTheme) {
        self.textView = textView
        self.language = language
        self.theme = theme
    }

    func textDidChange() { schedule(after: .milliseconds(150)) }

    func refresh() { schedule(after: .zero) }

    func cancel() { task?.cancel() }

    private func schedule(after delay: Duration) {
        generation += 1
        let current = generation
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return }
            }
            guard let self, let textView = self.textView else { return }
            let text = textView.string
            let language = self.language
            let tokens = await Task.detached(priority: .userInitiated) {
                SyntaxHighlighter.tokens(in: text, language: language)
            }.value
            guard !Task.isCancelled, current == self.generation else { return }
            self.apply(tokens)
        }
    }

    private func apply(_ tokens: [SyntaxToken]) {
        guard let layoutManager = textView?.layoutManager, let length = textView?.textStorage?.length else { return }
        let all = NSRange(location: 0, length: length)
        layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        for token in tokens where NSMaxRange(token.range) <= length {
            layoutManager.addTemporaryAttribute(.foregroundColor, value: theme.color(for: token.kind), forCharacterRange: token.range)
        }
    }
}
