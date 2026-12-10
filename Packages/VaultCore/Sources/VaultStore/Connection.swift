import Foundation
import SwiftData
import VaultModels

/// Saved server. Metadata only: secrets live in the Keychain, linked by `id`.
@Model
public final class Connection {
    @Attribute(.unique) public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var username: String
    public var authTypeRaw: String
    /// `SSHKeyRecord.id` of the key used when `authType == .key`.
    public var keyRef: UUID?
    public var folder: ConnectionFolder?
    public var tags: [String]
    public var colorRaw: String
    public var notes: String
    public var isProduction: Bool
    public var isFavorite: Bool
    public var lastConnected: Date?
    public var remoteStartPath: String
    public var localStartPath: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 22,
        username: String,
        authType: AuthType = .password,
        keyRef: UUID? = nil,
        folder: ConnectionFolder? = nil,
        tags: [String] = [],
        color: ColorTag = .none,
        notes: String = "",
        isProduction: Bool = false,
        isFavorite: Bool = false,
        remoteStartPath: String = "",
        localStartPath: String = ""
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.authTypeRaw = authType.rawValue
        self.keyRef = keyRef
        self.folder = folder
        self.tags = tags
        self.colorRaw = color.rawValue
        self.notes = notes
        self.isProduction = isProduction
        self.isFavorite = isFavorite
        self.lastConnected = nil
        self.remoteStartPath = remoteStartPath
        self.localStartPath = localStartPath
        self.createdAt = .now
    }

    public var authType: AuthType {
        get { AuthType(rawValue: authTypeRaw) ?? .password }
        set { authTypeRaw = newValue.rawValue }
    }

    public var color: ColorTag {
        get { ColorTag(rawValue: colorRaw) ?? .none }
        set { colorRaw = newValue.rawValue }
    }

    /// "user@host:port" (port omitted when 22).
    public var address: String {
        let base = username.isEmpty ? host : "\(username)@\(host)"
        return port == 22 ? base : "\(base):\(port)"
    }
}
