import Foundation

public enum FileColumn: String, CaseIterable, Sendable {
    case name, size, modified, permissions, owner

    public var title: String {
        switch self {
        case .name: "Name"
        case .size: "Size"
        case .modified: "Date Modified"
        case .permissions: "Permissions"
        case .owner: "Owner"
        }
    }
}

public struct FileSort: Equatable, Sendable {
    public var column: FileColumn
    public var ascending: Bool

    public init(column: FileColumn = .name, ascending: Bool = true) {
        self.column = column
        self.ascending = ascending
    }
}

/// Sorting and filtering run off the main thread. Names are turned into natural-sort keys
/// once per item (O(n)), so sorting 10 000 items does no locale work in the comparisons.
public enum FileListing {
    public static func prepare(_ items: [RemoteItem], sort: FileSort, filter: String, showHidden: Bool) -> [RemoteItem] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        let visible = items.filter { item in
            (showHidden || !item.isHidden)
                && (query.isEmpty || item.name.localizedStandardContains(query))
        }
        let keyed = visible.map { (item: $0, name: NaturalKey($0.name), owner: sort.column == .owner ? NaturalKey($0.owner ?? "") : nil) }
        let sorted = keyed.sorted { a, b in
            // Folders first, like Finder's "Keep folders on top".
            if a.item.isDirectoryLike != b.item.isDirectoryLike { return a.item.isDirectoryLike }
            let order: ComparisonResult
            switch sort.column {
            case .name: order = a.name.compare(b.name)
            case .size: order = compare(a.item.size, b.item.size)
            case .modified: order = compare(a.item.modified ?? .distantPast, b.item.modified ?? .distantPast)
            case .permissions: order = compare(a.item.permissions?.rawValue ?? 0, b.item.permissions?.rawValue ?? 0)
            case .owner: order = (a.owner ?? NaturalKey("")).compare(b.owner ?? NaturalKey(""))
            }
            if order == .orderedSame { return a.name.compare(b.name) == .orderedAscending }
            return sort.ascending ? order == .orderedAscending : order == .orderedDescending
        }
        return sorted.map(\.item)
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}

/// Finder-like order: case- and accent-insensitive, numbers by value ("file-2" < "file-10"),
/// digits before letters.
public struct NaturalKey: Sendable {
    enum Token: Sendable {
        case number(digits: Substring)  // without leading zeros
        case text([UInt32])              // folded unicode scalars
    }

    let tokens: [Token]
    /// Tie-breaker so different spellings never compare equal.
    let original: String

    public init(_ name: String) {
        original = name
        let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var tokens: [Token] = []
        var index = folded.startIndex
        while index < folded.endIndex {
            let isDigit = folded[index].isASCII && folded[index].isNumber
            var end = index
            while end < folded.endIndex, (folded[end].isASCII && folded[end].isNumber) == isDigit { end = folded.index(after: end) }
            let run = folded[index..<end]
            if isDigit {
                let trimmed = run.drop(while: { $0 == "0" })
                tokens.append(.number(digits: trimmed))
            } else {
                tokens.append(.text(run.unicodeScalars.map(\.value)))
            }
            index = end
        }
        self.tokens = tokens
    }

    public func compare(_ other: NaturalKey) -> ComparisonResult {
        for (a, b) in zip(tokens, other.tokens) {
            let order = Self.compare(a, b)
            if order != .orderedSame { return order }
        }
        if tokens.count != other.tokens.count { return tokens.count < other.tokens.count ? .orderedAscending : .orderedDescending }
        if original == other.original { return .orderedSame }
        return original < other.original ? .orderedAscending : .orderedDescending
    }

    private static func compare(_ a: Token, _ b: Token) -> ComparisonResult {
        switch (a, b) {
        case (.number(let x), .number(let y)):
            if x.count != y.count { return x.count < y.count ? .orderedAscending : .orderedDescending }
            return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
        case (.number, .text): return .orderedAscending
        case (.text, .number): return .orderedDescending
        case (.text(let x), .text(let y)):
            for (p, q) in zip(x, y) where p != q { return p < q ? .orderedAscending : .orderedDescending }
            return x.count == y.count ? .orderedSame : (x.count < y.count ? .orderedAscending : .orderedDescending)
        }
    }
}
