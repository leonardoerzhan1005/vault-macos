import Foundation

public enum RemoteItemKind: String, Sendable, Codable {
    case file, directory, symlink, other
}

/// POSIX permission bits with helpers for the chmod dialog.
public struct FilePermissions: Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue & 0o7777 }

    public init?(octal: String) {
        guard let value = UInt32(octal, radix: 8), value <= 0o7777 else { return nil }
        self.init(rawValue: value)
    }

    public var octal: String { String(rawValue, radix: 8).leftPadded(to: 3) }

    /// "rwxr-xr-x"
    public var description: String {
        let flags: [(UInt32, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        return String(flags.map { rawValue & $0.0 != 0 ? $0.1 : "-" })
    }

    public func has(_ bit: UInt32) -> Bool { rawValue & bit != 0 }

    public mutating func set(_ bit: UInt32, _ enabled: Bool) {
        if enabled { rawValue |= bit } else { rawValue &= ~bit }
    }
}

/// One entry in a directory listing. Value type, cheap to copy, safe to send across actors.
public struct RemoteItem: Hashable, Sendable, Codable, Identifiable {
    public var id: RemotePath { path }
    public let path: RemotePath
    public let kind: RemoteItemKind
    public let size: Int64
    public let modified: Date?
    public let permissions: FilePermissions?
    public let owner: String?
    public let group: String?
    /// For symlinks: the kind of the target, when known.
    public let linkTargetKind: RemoteItemKind?

    public init(
        path: RemotePath,
        kind: RemoteItemKind,
        size: Int64 = 0,
        modified: Date? = nil,
        permissions: FilePermissions? = nil,
        owner: String? = nil,
        group: String? = nil,
        linkTargetKind: RemoteItemKind? = nil
    ) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
        self.permissions = permissions
        self.owner = owner
        self.group = group
        self.linkTargetKind = linkTargetKind
    }

    public var name: String { path.lastComponent }
    public var isDirectoryLike: Bool { kind == .directory || linkTargetKind == .directory }
    public var isHidden: Bool { name.hasPrefix(".") }
}

extension String {
    func leftPadded(to length: Int, with pad: Character = "0") -> String {
        count >= length ? self : String(repeating: pad, count: length - count) + self
    }
}
