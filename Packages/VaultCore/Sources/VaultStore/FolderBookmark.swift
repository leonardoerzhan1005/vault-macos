import Foundation
import SwiftData

/// A bookmarked folder on a server (used from stage 2).
@Model
public final class FolderBookmark {
    @Attribute(.unique) public var id: UUID
    public var connectionID: UUID
    public var path: String
    public var title: String
    public var createdAt: Date

    public init(id: UUID = UUID(), connectionID: UUID, path: String, title: String) {
        self.id = id
        self.connectionID = connectionID
        self.path = path
        self.title = title
        self.createdAt = .now
    }
}

/// A recently visited folder on a server (feeds the ⌘K palette).
@Model
public final class RecentPath {
    @Attribute(.unique) public var id: UUID
    public var connectionID: UUID
    public var path: String
    public var visitedAt: Date

    public init(id: UUID = UUID(), connectionID: UUID, path: String, visitedAt: Date = .now) {
        self.id = id
        self.connectionID = connectionID
        self.path = path
        self.visitedAt = visitedAt
    }
}
