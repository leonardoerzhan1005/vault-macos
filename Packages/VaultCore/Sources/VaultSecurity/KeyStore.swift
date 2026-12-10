import CryptoKit
import Foundation
import Security
import VaultModels

/// Public description of a stored key, mirrored into SwiftData (`SSHKeyRecord`) by the app.
public struct SSHKeyInfo: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let name: String
    public let publicKey: SSHPublicKey
    public let isSecureEnclave: Bool

    public var algorithm: String { publicKey.keyType }
    public var fingerprint: String { publicKey.fingerprint }
}

/// Imports and generates SSH keys. Private material goes to the Keychain behind
/// Touch ID; Secure Enclave keys never leave the chip.
public actor KeyStore {
    private let keychain: any KeychainService
    private let gate: BiometricGate

    public init(keychain: any KeychainService, gate: BiometricGate) {
        self.keychain = keychain
        self.gate = gate
    }

    /// Imports an OpenSSH private key file. The decrypted key is stored in the Keychain
    /// with `.userPresence`, so the original passphrase is not needed afterwards.
    public func importOpenSSHKey(contents: String, passphrase: String?, name: String) throws -> SSHKeyInfo {
        let parsed = try OpenSSHKeyParser.parse(contents, passphrase: passphrase)
        let id = UUID()
        let encoded = try JSONEncoder().encode(parsed.material)
        try keychain.store(encoded, for: SecretKey(owner: id, kind: .privateKey), protection: .userPresence)
        Log.keys.info("Imported \(parsed.publicKey.keyType, privacy: .public) key")
        let comment = parsed.publicKey.comment.isEmpty ? name : parsed.publicKey.comment
        return SSHKeyInfo(
            id: id, name: name,
            publicKey: SSHPublicKey(blob: parsed.publicKey.blob, comment: comment),
            isSecureEnclave: false)
    }

    /// Creates a non-exportable P-256 key inside the Secure Enclave. Every signature
    /// requires Touch ID / the Mac password.
    public func generateSecureEnclaveKey(name: String) throws -> SSHKeyInfo {
        guard SecureEnclave.isAvailable else { throw VaultError.secureEnclaveUnavailable }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error)
        else {
            throw VaultError.secureEnclaveUnavailable
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: access)
        let id = UUID()
        let material = SSHPrivateKeyMaterial.secureEnclaveP256(dataRepresentation: key.dataRepresentation)
        try keychain.store(
            try JSONEncoder().encode(material),
            for: SecretKey(owner: id, kind: .secureEnclaveKey), protection: .whenUnlocked)
        Log.keys.info("Generated Secure Enclave key")
        let publicKey = SSHPublicKey.ecdsaP256(x963: key.publicKey.x963Representation, comment: name)
        return SSHKeyInfo(id: id, name: name, publicKey: publicKey, isSecureEnclave: true)
    }

    /// Loads private material (prompts for Touch ID if needed). Used for SSH auth and backups.
    public func material(for keyID: UUID, reason: String = "use your SSH key") async throws -> SSHPrivateKeyMaterial {
        if let handle = try keychain.read(SecretKey(owner: keyID, kind: .secureEnclaveKey), context: nil) {
            return try JSONDecoder().decode(SSHPrivateKeyMaterial.self, from: handle)
        }
        let context = try await gate.authenticate(reason: reason)
        guard let data = try keychain.read(SecretKey(owner: keyID, kind: .privateKey), context: context) else {
            throw VaultError.keyMalformed
        }
        return try JSONDecoder().decode(SSHPrivateKeyMaterial.self, from: data)
    }

    /// Like `material(for:)` but always asks for Touch ID (ssh-agent signatures).
    /// Secure Enclave keys ask by themselves when they sign.
    public func materialRequiringPresence(for keyID: UUID, reason: String) async throws -> SSHPrivateKeyMaterial {
        if let handle = try keychain.read(SecretKey(owner: keyID, kind: .secureEnclaveKey), context: nil) {
            return try JSONDecoder().decode(SSHPrivateKeyMaterial.self, from: handle)
        }
        let context = try await gate.authenticateFresh(reason: reason)
        guard let data = try keychain.read(SecretKey(owner: keyID, kind: .privateKey), context: context) else {
            throw VaultError.keyMalformed
        }
        return try JSONDecoder().decode(SSHPrivateKeyMaterial.self, from: data)
    }

    /// Restores material from a backup under a known id.
    public func restore(_ material: SSHPrivateKeyMaterial, id: UUID) throws {
        if case .secureEnclaveP256 = material { return }  // device-bound, never in backups
        try keychain.store(
            try JSONEncoder().encode(material), for: SecretKey(owner: id, kind: .privateKey), protection: .userPresence)
    }

    public func delete(_ keyID: UUID) throws {
        try keychain.removeAll(owner: keyID)
    }
}
