import Foundation
import VaultModels
import VaultSecurity

/// Plaintext content of an encrypted backup. Only ever written to disk through `BackupCrypto`.
public struct BackupArchive: Codable, Sendable, Equatable {
    public struct Folder: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var sortIndex: Int
        public init(id: UUID, name: String, sortIndex: Int) {
            self.id = id; self.name = name; self.sortIndex = sortIndex
        }
    }

    public struct ConnectionEntry: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var host: String
        public var port: Int
        public var username: String
        public var authType: AuthType
        public var keyRef: UUID?
        public var folderID: UUID?
        public var tags: [String]
        public var color: ColorTag
        public var notes: String
        public var isProduction: Bool
        public var isFavorite: Bool
        public var remoteStartPath: String
        public var localStartPath: String
        /// Present only when the user chose to include passwords.
        public var password: String?

        public init(
            id: UUID, name: String, host: String, port: Int, username: String, authType: AuthType,
            keyRef: UUID?, folderID: UUID?, tags: [String], color: ColorTag, notes: String,
            isProduction: Bool, isFavorite: Bool, remoteStartPath: String, localStartPath: String,
            password: String?
        ) {
            self.id = id; self.name = name; self.host = host; self.port = port; self.username = username
            self.authType = authType; self.keyRef = keyRef; self.folderID = folderID; self.tags = tags
            self.color = color; self.notes = notes; self.isProduction = isProduction; self.isFavorite = isFavorite
            self.remoteStartPath = remoteStartPath; self.localStartPath = localStartPath; self.password = password
        }
    }

    public struct KeyEntry: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var publicKey: String
        public var fingerprint: String
        /// Nil for Secure Enclave keys: they cannot leave this Mac.
        public var material: SSHPrivateKeyMaterial?

        public init(id: UUID, name: String, publicKey: String, fingerprint: String, material: SSHPrivateKeyMaterial?) {
            self.id = id; self.name = name; self.publicKey = publicKey
            self.fingerprint = fingerprint; self.material = material
        }
    }

    public var createdAt: Date
    public var folders: [Folder]
    public var connections: [ConnectionEntry]
    public var keys: [KeyEntry]

    public init(createdAt: Date = .now, folders: [Folder], connections: [ConnectionEntry], keys: [KeyEntry]) {
        self.createdAt = createdAt
        self.folders = folders
        self.connections = connections
        self.keys = keys
    }

    public func sealed(password: String, iterations: Int = BackupCrypto.defaultIterations) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try BackupCrypto.encrypt(try encoder.encode(self), password: password, iterations: iterations)
    }

    public static func open(_ file: Data, password: String) throws -> BackupArchive {
        let plaintext = try BackupCrypto.decrypt(file, password: password)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupArchive.self, from: plaintext)
        } catch {
            throw VaultError.backupCorrupted
        }
    }
}
