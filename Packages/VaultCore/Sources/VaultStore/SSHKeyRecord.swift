import Foundation
import SwiftData

/// Public metadata of an SSH key. The private part is in the Keychain
/// (imported keys) or in the Secure Enclave (generated keys).
@Model
public final class SSHKeyRecord {
    @Attribute(.unique) public var id: UUID
    public var name: String
    /// "ssh-ed25519", "ecdsa-sha2-nistp256", "ssh-rsa", ...
    public var algorithm: String
    /// Full OpenSSH public key line: "<type> <base64> <comment>".
    public var publicKey: String
    /// "SHA256:..."
    public var fingerprint: String
    public var isSecureEnclave: Bool
    public var createdAt: Date

    public init(
        id: UUID,
        name: String,
        algorithm: String,
        publicKey: String,
        fingerprint: String,
        isSecureEnclave: Bool,
        createdAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.algorithm = algorithm
        self.publicKey = publicKey
        self.fingerprint = fingerprint
        self.isSecureEnclave = isSecureEnclave
        self.createdAt = createdAt
    }
}
