import CryptoKit
import Foundation
import VaultModels

public enum ECDSACurve: String, Sendable, Codable {
    case p256 = "nistp256"
    case p384 = "nistp384"
    case p521 = "nistp521"

    public var keyType: String { "ecdsa-sha2-\(rawValue)" }
    var scalarLength: Int {
        switch self {
        case .p256: 32
        case .p384: 48
        case .p521: 66
        }
    }
}

public struct RSAComponents: Sendable, Codable, Equatable {
    public let modulus: Data
    public let publicExponent: Data
    public let privateExponent: Data
    public let iqmp: Data
    public let p: Data
    public let q: Data
}

/// Decrypted private key material. Only ever stored in the Keychain.
public enum SSHPrivateKeyMaterial: Sendable, Codable, Equatable {
    case ed25519(seed: Data)
    case ecdsa(curve: ECDSACurve, privateScalar: Data)
    case rsa(RSAComponents)
    /// Opaque, device-bound handle of a Secure Enclave key (not the key itself).
    case secureEnclaveP256(dataRepresentation: Data)

    public var keyType: String {
        switch self {
        case .ed25519: "ssh-ed25519"
        case .ecdsa(let curve, _): curve.keyType
        case .rsa: "ssh-rsa"
        case .secureEnclaveP256: ECDSACurve.p256.keyType
        }
    }
}

/// An SSH public key in wire form with OpenSSH helpers.
public struct SSHPublicKey: Sendable, Hashable {
    public let blob: Data
    public let comment: String

    public init(blob: Data, comment: String) {
        self.blob = blob
        self.comment = comment
    }

    public var keyType: String {
        var reader = SSHReader(blob)
        return (try? reader.readUTF8()) ?? "unknown"
    }

    /// "ssh-ed25519 AAAA... comment"
    public var openSSHLine: String {
        let base = "\(keyType) \(blob.base64EncodedString())"
        return comment.isEmpty ? base : "\(base) \(comment)"
    }

    /// "SHA256:..." exactly as `ssh-keygen -l` prints it.
    public var fingerprint: String {
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    public static func ecdsaP256(x963: Data, comment: String) -> SSHPublicKey {
        var w = SSHWriter()
        w.writeString(ECDSACurve.p256.keyType)
        w.writeString(ECDSACurve.p256.rawValue)
        w.writeString(Array(x963))
        return SSHPublicKey(blob: Data(w.bytes), comment: comment)
    }
}

public struct ParsedSSHKey: Sendable {
    public let material: SSHPrivateKeyMaterial
    public let publicKey: SSHPublicKey
}
