import Foundation
import SwiftData

/// A sidebar group of connections.
@Model
public final class ConnectionFolder {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var sortIndex: Int
    @Relationship(deleteRule: .nullify, inverse: \Connection.folder)
    public var connections: [Connection]

    public init(id: UUID = UUID(), name: String, sortIndex: Int = 0) {
        self.id = id
        self.name = name
        self.sortIndex = sortIndex
        self.connections = []
    }
}
