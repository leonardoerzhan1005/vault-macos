import Foundation

/// Start offsets (UTF-16) of every line, kept up to date edit by edit so the line-number
/// gutter and the "line:column" display never rescan a large file per keystroke.
public struct LineIndex: Sendable, Equatable {
    /// `starts[0] == 0`; one entry per line (a trailing newline starts an empty last line).
    public private(set) var starts: [Int] = [0]

    public init(_ text: NSString) {
        starts = [0] + Self.newlineOffsets(in: text, range: NSRange(location: 0, length: text.length)).map { $0 + 1 }
    }

    public init(_ text: String) { self.init(text as NSString) }

    public var lineCount: Int { starts.count }

    /// 0-based line containing `offset` (an offset at a line start belongs to that line).
    public func line(containing offset: Int) -> Int {
        var low = 0, high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// 1-based line and column (in UTF-16 units) for the status bar.
    public func position(of offset: Int) -> (line: Int, column: Int) {
        let line = line(containing: offset)
        return (line + 1, offset - starts[line] + 1)
    }

    /// Applies one edit as NSTextStorage reports it: `editedRange` is the new text's range,
    /// `delta` the change in length. `text` is the storage after the edit.
    public mutating func update(editedRange: NSRange, delta: Int, in text: NSString) {
        let oldEnd = editedRange.location + editedRange.length - delta
        // Lines that started inside the replaced text are gone…
        let first = starts.firstIndex { $0 > editedRange.location } ?? starts.count
        let last = starts.firstIndex { $0 > oldEnd } ?? starts.count
        // …lines after it move by delta…
        let tail = starts[last...].map { $0 + delta }
        // …and the new text may start new ones.
        let added = Self.newlineOffsets(in: text, range: editedRange).map { $0 + 1 }
        starts = Array(starts[..<first]) + added + tail
    }

    private static func newlineOffsets(in text: NSString, range: NSRange) -> [Int] {
        var result: [Int] = []
        let chunk = 8192
        var buffer = [unichar](repeating: 0, count: chunk)
        var location = range.location
        let end = range.location + range.length
        while location < end {
            let length = min(chunk, end - location)
            text.getCharacters(&buffer, range: NSRange(location: location, length: length))
            for index in 0..<length where buffer[index] == 10 { result.append(location + index) }
            location += length
        }
        return result
    }
}

/// Small text transformations of the editor, kept here so they can be unit tested.
public enum TextEditing {
    /// Leading spaces and tabs of `line`.
    public static func leadingWhitespace(of line: Substring) -> Substring {
        line.prefix { $0 == " " || $0 == "\t" }
    }

    /// What to insert on Return: newline + current indentation, one level deeper after an
    /// opening bracket (or ":" in Python/YAML).
    public static func newline(after lineBeforeCursor: Substring, language: SyntaxLanguage, indentUnit: String) -> String {
        var indent = String(leadingWhitespace(of: lineBeforeCursor))
        let trimmed = lineBeforeCursor.trimmingCharacters(in: .whitespaces)
        if let last = trimmed.last, language.indentOpeners.contains(last) { indent += indentUnit }
        return "\n" + indent
    }

    /// Adds or removes `token` + space at the start of every line (after indentation).
    /// If every non-empty line is commented, uncomments; otherwise comments.
    public static func toggleComment(_ lines: [Substring], token: String) -> [String] {
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allCommented = !content.isEmpty && content.allSatisfy {
            $0.dropFirst(leadingWhitespace(of: $0).count).hasPrefix(token)
        }
        let column = content.map { leadingWhitespace(of: $0).count }.min() ?? 0
        return lines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return String(line) }
            if allCommented {
                let indent = leadingWhitespace(of: line)
                var rest = line.dropFirst(indent.count).dropFirst(token.count)
                if rest.first == " " { rest = rest.dropFirst() }
                return String(indent) + rest
            }
            let index = line.index(line.startIndex, offsetBy: column)
            return String(line[..<index]) + token + " " + line[index...]
        }
    }

    /// Indents (or outdents) each line by one unit.
    public static func shift(_ lines: [Substring], right: Bool, indentUnit: String, tabWidth: Int) -> [String] {
        lines.map { line in
            if right { return line.isEmpty ? "" : indentUnit + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            let spaces = line.prefix { $0 == " " }.count
            return String(line.dropFirst(min(spaces, max(1, indentUnit == "\t" ? tabWidth : indentUnit.count))))
        }
    }

    /// Text that is safe to edit as UTF-8: no NUL bytes (binary) and valid UTF-8.
    public static func decodeText(_ data: Data) -> String? {
        if data.prefix(8192).contains(0) { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Line ending used by most lines ("\r\n" files are kept that way on save).
    public static func dominantLineEnding(_ text: String) -> String {
        let crlf = text.components(separatedBy: "\r\n").count - 1
        let lf = text.filter { $0 == "\n" }.count
        return crlf > 0 && crlf * 2 >= lf ? "\r\n" : "\n"
    }
}
