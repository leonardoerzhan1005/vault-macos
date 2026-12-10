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

/// Sorting and filtering run off the main thread; 10 000 items sort in a few ms.
public enum FileListing {
    public static func prepare(_ items: [RemoteItem], sort: FileSort, filter: String, showHidden: Bool) -> [RemoteItem] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        let visible = items.filter { item in
            (showHidden || !item.isHidden)
                && (query.isEmpty || item.name.localizedStandardContains(query))
        }
        return visible.sorted { a, b in
            // Folders first, like Finder's "Keep folders on top".
            if a.isDirectoryLike != b.isDirectoryLike { return a.isDirectoryLike }
            let order: ComparisonResult
            switch sort.column {
            case .name: order = a.name.localizedStandardCompare(b.name)
            case .size: order = compare(a.size, b.size)
            case .modified: order = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .permissions: order = compare(a.permissions?.rawValue ?? 0, b.permissions?.rawValue ?? 0)
            case .owner: order = (a.owner ?? "").localizedStandardCompare(b.owner ?? "")
            }
            if order == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return sort.ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}
