import Foundation
import VaultModels
import VaultSecurity

public struct SSHEndpoint: Sendable, Hashable {
    public let host: String
    public let port: Int
    public let username: String

    public init(host: String, port: Int, username: String) {
        self.host = host
        self.port = port
        self.username = username
    }

    public var displayName: String { port == 22 ? "\(username)@\(host)" : "\(username)@\(host):\(port)" }
}

public enum SSHCredential: Sendable {
    case password(String)
    case privateKey(SSHPrivateKeyMaterial)
    /// "Agent" sign-in: every key in the vault, offered in order until the server accepts one.
    case privateKeys([SSHPrivateKeyMaterial])
}

/// Asked when the server's host key is not trusted yet (or has changed).
public struct HostKeyChallenge: Sendable, Identifiable {
    public let id = UUID()
    public let host: String
    public let port: Int
    public let key: SSHPublicKey
    public let verdict: HostKeyVerdict
}

/// Returns true to trust the key and continue connecting.
public typealias HostKeyApprover = @Sendable (HostKeyChallenge) async -> Bool

public enum SessionState: Sendable, Equatable {
    case idle
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case disconnected
    case failed(String)

    public var isUsable: Bool { self == .connected }
}
