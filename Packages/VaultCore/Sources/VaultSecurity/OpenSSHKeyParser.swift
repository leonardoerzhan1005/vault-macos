import CryptoKit
import Foundation
import VaultModels

/// Parses "-----BEGIN OPENSSH PRIVATE KEY-----" files (openssh-key-v1), including
/// passphrase-protected ones (bcrypt KDF + aes256-ctr / aes128-ctr / aes192-ctr).
/// Supports ed25519, ecdsa-sha2-nistp256/384/521 and ssh-rsa.
public enum OpenSSHKeyParser {
    private static let authMagic = Array("openssh-key-v1".utf8) + [0]

    /// Returns true when the file is encrypted and needs a passphrase.
    public static func isEncrypted(_ fileContents: String) throws -> Bool {
        let raw = try decodeArmor(fileContents)
        var reader = SSHReader(raw)
        _ = try reader.readBytes(authMagic.count)
        return try reader.readUTF8() != "none"
    }

    public static func parse(_ fileContents: String, passphrase: String?) throws -> ParsedSSHKey {
        do {
            return try parseUnchecked(fileContents, passphrase: passphrase)
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.keyMalformed
        }
    }

    private static func parseUnchecked(_ fileContents: String, passphrase: String?) throws -> ParsedSSHKey {
        let raw = try decodeArmor(fileContents)
        var reader = SSHReader(raw)
        let magic = try reader.readBytes(authMagic.count)
        guard magic == authMagic else { throw VaultError.keyMalformed }

        let cipher = try reader.readUTF8()
        let kdf = try reader.readUTF8()
        let kdfOptions = try reader.readString()
        let keyCount = try reader.readUInt32()
        guard keyCount == 1 else { throw VaultError.keyFormatUnsupported("files with \(keyCount) keys") }
        let publicBlob = try reader.readString()
        var privateSection = try reader.readString()

        if cipher != "none" {
            guard kdf == "bcrypt" else { throw VaultError.keyFormatUnsupported("KDF \(kdf)") }
            guard let passphrase, !passphrase.isEmpty else { throw VaultError.keyPassphraseRequired }
            let keyLength: Int
            switch cipher {
            case "aes256-ctr": keyLength = 32
            case "aes192-ctr": keyLength = 24
            case "aes128-ctr": keyLength = 16
            default: throw VaultError.keyFormatUnsupported("cipher \(cipher)")
            }
            var options = SSHReader(kdfOptions)
            let salt = try options.readString()
            let rounds = try options.readUInt32()
            // A crafted file must fail cleanly, not crash (0) or hang for hours (huge).
            guard (1...10_000).contains(rounds) else { throw VaultError.keyMalformed }
            let derived = BcryptPBKDF.deriveKey(
                password: Array(passphrase.utf8), salt: salt,
                keyLength: keyLength + 16, rounds: Int(rounds))
            privateSection = try AESCTR.crypt(
                privateSection, key: Array(derived[0..<keyLength]), iv: Array(derived[keyLength...]))
        }

        var priv = SSHReader(privateSection)
        let check1 = try priv.readUInt32()
        let check2 = try priv.readUInt32()
        guard check1 == check2 else {
            throw cipher == "none" ? VaultError.keyMalformed : VaultError.keyPassphraseWrong
        }

        let keyType = try priv.readUTF8()
        let material: SSHPrivateKeyMaterial
        switch keyType {
        case "ssh-ed25519":
            _ = try priv.readString()                 // public key (32)
            let secret = try priv.readString()       // seed (32) || public (32)
            guard secret.count == 64 else { throw VaultError.keyMalformed }
            let seed = Data(secret[0..<32])
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            guard Array(key.publicKey.rawRepresentation) == Array(secret[32...]) else { throw VaultError.keyMalformed }
            material = .ed25519(seed: seed)

        case "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521":
            let curveName = try priv.readUTF8()
            guard let curve = ECDSACurve(rawValue: curveName), curve.keyType == keyType else {
                throw VaultError.keyMalformed
            }
            let point = try priv.readString()
            let scalarBytes = try priv.readMPInt()
            let scalar = leftPad(scalarBytes, to: curve.scalarLength)
            try validateECDSA(curve: curve, scalar: scalar, point: point)
            material = .ecdsa(curve: curve, privateScalar: Data(scalar))

        case "ssh-rsa":
            let n = try priv.readMPInt()
            let e = try priv.readMPInt()
            let d = try priv.readMPInt()
            let iqmp = try priv.readMPInt()
            let p = try priv.readMPInt()
            let q = try priv.readMPInt()
            guard n.count >= 128 else { throw VaultError.keyFormatUnsupported("RSA keys shorter than 1024 bits") }
            material = .rsa(RSAComponents(
                modulus: Data(n), publicExponent: Data(e), privateExponent: Data(d),
                iqmp: Data(iqmp), p: Data(p), q: Data(q)))

        default:
            throw VaultError.keyFormatUnsupported(keyType)
        }

        let comment = (try? priv.readUTF8()) ?? ""
        return ParsedSSHKey(material: material, publicKey: SSHPublicKey(blob: Data(publicBlob), comment: comment))
    }

    private static func validateECDSA(curve: ECDSACurve, scalar: [UInt8], point: [UInt8]) throws {
        let derived: Data
        switch curve {
        case .p256: derived = try P256.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation
        case .p384: derived = try P384.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation
        case .p521: derived = try P521.Signing.PrivateKey(rawRepresentation: scalar).publicKey.x963Representation
        }
        guard Array(derived) == point else { throw VaultError.keyMalformed }
    }

    private static func leftPad(_ bytes: [UInt8], to length: Int) -> [UInt8] {
        bytes.count >= length ? bytes : [UInt8](repeating: 0, count: length - bytes.count) + bytes
    }

    static func decodeArmor(_ text: String) throws -> [UInt8] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("-----BEGIN RSA PRIVATE KEY-----")
            || trimmed.hasPrefix("-----BEGIN EC PRIVATE KEY-----")
            || trimmed.hasPrefix("-----BEGIN PRIVATE KEY-----")
            || trimmed.hasPrefix("-----BEGIN ENCRYPTED PRIVATE KEY-----") {
            throw VaultError.keyFormatUnsupported(
                "legacy PEM. Convert it with: ssh-keygen -p -f <key> (this rewrites it in OpenSSH format)")
        }
        if trimmed.hasPrefix("PuTTY-User-Key-File") {
            throw VaultError.keyFormatUnsupported("PuTTY .ppk. Export it from PuTTYgen as an OpenSSH key")
        }
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let end = "-----END OPENSSH PRIVATE KEY-----"
        guard let start = trimmed.range(of: begin), let stop = trimmed.range(of: end),
              start.upperBound <= stop.lowerBound else {
            throw VaultError.keyMalformed
        }
        let body = trimmed[start.upperBound..<stop.lowerBound].filter { !$0.isWhitespace }
        guard let data = Data(base64Encoded: String(body)) else { throw VaultError.keyMalformed }
        return Array(data)
    }
}
