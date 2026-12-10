import CommonCrypto
import CryptoKit
import Foundation
import VaultModels

/// Password-based encryption for backups: PBKDF2-HMAC-SHA256 (600 000 iterations,
/// random 16-byte salt) → AES-256-GCM. The envelope is JSON so it stays readable/versioned.
public enum BackupCrypto {
    public static let defaultIterations = 600_000

    public struct Envelope: Codable, Sendable, Equatable {
        public var format = "vault-backup"
        public var version = 1
        public var kdf = "pbkdf2-sha256"
        public var iterations: Int
        public var salt: Data
        /// nonce || ciphertext || tag (CryptoKit "combined" representation).
        public var sealed: Data
    }

    public static func encrypt(_ plaintext: Data, password: String, iterations: Int = defaultIterations) throws -> Data {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw VaultError.keychain(status: status) }
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        guard let sealed = try AES.GCM.seal(plaintext, using: key).combined else { throw VaultError.backupCorrupted }
        let envelope = Envelope(iterations: iterations, salt: salt, sealed: sealed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(envelope)
    }

    public static func decrypt(_ file: Data, password: String) throws -> Data {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: file),
              envelope.format == "vault-backup", envelope.version == 1, envelope.kdf == "pbkdf2-sha256",
              (100_000...10_000_000).contains(envelope.iterations), envelope.salt.count >= 16
        else { throw VaultError.backupCorrupted }
        let key = try deriveKey(password: password, salt: envelope.salt, iterations: envelope.iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: envelope.sealed)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw VaultError.backupPasswordWrong
        }
    }

    static func deriveKey(password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltPtr in
            passwordBytes.withUnsafeBufferPointer { pwPtr in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwPtr.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                    passwordBytes.count,
                    saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                    &derived, derived.count)
            }
        }
        guard status == Int32(kCCSuccess) else { throw VaultError.backupCorrupted }
        return SymmetricKey(data: derived)
    }
}
