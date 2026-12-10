import Foundation

/// What a piece of code is; the editor theme maps each kind to a color.
public enum SyntaxKind: String, Sendable, CaseIterable, Codable {
    case keyword, string, comment, number, constant, type, function, variable
    case property, tag, attribute, entity, meta, heading, emphasis, link
}

public struct SyntaxToken: Sendable, Equatable {
    /// UTF-16 range, as NSString / NSTextStorage count.
    public let range: NSRange
    public let kind: SyntaxKind

    public init(range: NSRange, kind: SyntaxKind) {
        self.range = range
        self.kind = kind
    }
}

public enum SyntaxHighlighter {
    /// Tokens in document order. A token may be followed by narrower tokens inside it
    /// (e.g. a tag and its attributes); apply them in order and the later one wins.
    public static func tokens(in text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        tokens(in: text as NSString, range: NSRange(location: 0, length: (text as NSString).length), language: language)
    }

    public static func tokens(in text: NSString, range: NSRange, language: SyntaxLanguage) -> [SyntaxToken] {
        guard let grammar = Grammars.grammar(for: language) else { return [] }
        var result: [SyntaxToken] = []
        grammar.tokenize(text, range: range, into: &result, depth: 0)
        return result
    }

    /// The kind shown at `offset` after applying `tokens` in order (tests, hover info).
    public static func kind(at offset: Int, in tokens: [SyntaxToken]) -> SyntaxKind? {
        var kind: SyntaxKind?
        for token in tokens where NSLocationInRange(offset, token.range) { kind = token.kind }
        return kind
    }
}

/// A set of rules compiled into one alternation, scanned left to right. Because the
/// leftmost match wins, a keyword inside a string or comment is never highlighted.
final class Grammar: @unchecked Sendable {  // immutable after init; NSRegularExpression is thread-safe
    enum Target: Sendable {
        case kind(SyntaxKind)
        /// Highlight the captured text with another grammar (CSS in <style>, JS in <script>).
        case grammar(@Sendable () -> Grammar)
    }

    struct Rule: Sendable {
        var pattern: String
        var kind: SyntaxKind?
        /// Named groups `(?<name>…)` in `pattern` (letters only) and what they are.
        var captures: [(name: String, target: Target)] = []

        init(_ pattern: String, _ kind: SyntaxKind?, captures: [(name: String, target: Target)] = []) {
            self.pattern = pattern
            self.kind = kind
            self.captures = captures
        }
    }

    private let regex: NSRegularExpression
    private let rules: [Rule]

    init(_ rules: [Rule]) {
        self.rules = rules
        var parts: [String] = []
        for (index, rule) in rules.enumerated() {
            var pattern = rule.pattern
            for capture in rule.captures {
                pattern = pattern.replacingOccurrences(of: "(?<\(capture.name)>", with: "(?<r\(index)x\(capture.name)>")
            }
            parts.append("(?<r\(index)>\(pattern))")
        }
        do {
            regex = try NSRegularExpression(pattern: parts.joined(separator: "|"))
        } catch {
            // Grammars are constants covered by tests; a broken one is a programming error.
            preconditionFailure("Invalid grammar: \(error)")
        }
    }

    func tokenize(_ text: NSString, range: NSRange, into tokens: inout [SyntaxToken], depth: Int) {
        guard range.length > 0 else { return }
        for match in regex.matches(in: text as String, range: range) {
            guard let index = rules.indices.first(where: { match.range(withName: "r\($0)").location != NSNotFound }) else { continue }
            let rule = rules[index]
            let whole = match.range(withName: "r\(index)")
            guard whole.length > 0 else { continue }
            if let kind = rule.kind { tokens.append(SyntaxToken(range: whole, kind: kind)) }
            for capture in rule.captures {
                let part = match.range(withName: "r\(index)x\(capture.name)")
                guard part.location != NSNotFound, part.length > 0 else { continue }
                switch capture.target {
                case .kind(let kind):
                    tokens.append(SyntaxToken(range: part, kind: kind))
                case .grammar(let make):
                    if depth < 4 { make().tokenize(text, range: part, into: &tokens, depth: depth + 1) }
                }
            }
        }
    }
}
