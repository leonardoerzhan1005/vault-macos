import Foundation

/// Subsequence matching for the ⌘K palette: "prdweb" finds "production-web-1".
/// Rewards matches at word starts and consecutive runs; shorter texts win ties.
public enum FuzzyMatch {
    /// nil when not every query character appears in order.
    public static func score(_ query: String, in text: String) -> Int? {
        let needle = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !needle.isEmpty else { return 0 }
        let haystack = Array(text.lowercased())
        var score = 0
        var matched = 0
        var previous = -2
        for (index, character) in haystack.enumerated() where matched < needle.count {
            guard character == needle[matched] else { continue }
            var points = 1
            if previous == index - 1 { points += 5 }
            if index == 0 || Self.separators.contains(haystack[index - 1]) { points += 8 }
            score += points
            previous = index
            matched += 1
        }
        guard matched == needle.count else { return nil }
        if haystack.starts(with: needle) { score += 20 }
        return score - haystack.count / 8
    }

    private static let separators: Set<Character> = [" ", "/", ".", "_", "-", "@", ":"]
}
