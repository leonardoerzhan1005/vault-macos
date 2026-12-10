import Foundation

/// A normalized POSIX path on a remote (or local) file system.
/// Always absolute, never ends with "/" except for the root.
public struct RemotePath: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let string: String

    public static let root = RemotePath(normalized: "/")

    public init(_ raw: String) {
        self.init(normalized: RemotePath.normalize(raw))
    }

    private init(normalized: String) {
        self.string = normalized
    }

    public var description: String { string }
    public var isRoot: Bool { string == "/" }

    public var components: [String] {
        string.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    public var lastComponent: String { components.last ?? "/" }

    public var parent: RemotePath {
        var parts = components
        guard !parts.isEmpty else { return .root }
        parts.removeLast()
        return RemotePath("/" + parts.joined(separator: "/"))
    }

    public func appending(_ component: String) -> RemotePath {
        RemotePath(isRoot ? "/" + component : string + "/" + component)
    }

    /// Paths from root to self, inclusive — used for breadcrumbs.
    public var ancestry: [RemotePath] {
        var result: [RemotePath] = [.root]
        var current = RemotePath.root
        for part in components {
            current = current.appending(part)
            result.append(current)
        }
        return result
    }

    public static func < (lhs: RemotePath, rhs: RemotePath) -> Bool { lhs.string < rhs.string }

    static func normalize(_ raw: String) -> String {
        var stack: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !stack.isEmpty { stack.removeLast() }
            default: stack.append(part)
            }
        }
        return "/" + stack.joined(separator: "/")
    }
}
