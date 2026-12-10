import CryptoKit
import Foundation
import Security
import VaultModels

/// Produces SSH signature blobs (RFC 4253 §6.6, RFC 5656, RFC 8332) for the agent.
public enum SSHSigner {
    /// SSH_AGENT_RSA_SHA2_256 / SSH_AGENT_RSA_SHA2_512 sign-request flags.
    public static let rsaSHA256Flag: UInt32 = 2
    public static let rsaSHA512Flag: UInt32 = 4

    /// Signs `data` and returns `string(algorithm) || string(signature)`.
    public static func sign(_ data: Data, with material: SSHPrivateKeyMaterial, flags: UInt32 = 0) throws -> Data {
        var writer = SSHWriter()
        switch material {
        case .ed25519(let seed):
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
            writer.writeString("ssh-ed25519")
            writer.writeString(Array(try key.signature(for: data)))
        case .ecdsa(let curve, let scalar):
            let raw: Data
            switch curve {
            case .p256: raw = try P256.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            case .p384: raw = try P384.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            case .p521: raw = try P521.Signing.PrivateKey(rawRepresentation: scalar).signature(for: data).rawRepresentation
            }
            writer.writeString(curve.keyType)
            writer.writeString(ecdsaSignature(raw, scalarLength: curve.scalarLength))
        case .secureEnclaveP256(let handle):
            // The Secure Enclave asks for Touch ID itself (the key requires user presence).
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: handle)
            writer.writeString(ECDSACurve.p256.keyType)
            writer.writeString(ecdsaSignature(try key.signature(for: data).rawRepresentation, scalarLength: 32))
        case .rsa(let parts):
            let (algorithm, name): (SecKeyAlgorithm, String)
            if flags & rsaSHA512Flag != 0 {
                (algorithm, name) = (.rsaSignatureMessagePKCS1v15SHA512, "rsa-sha2-512")
            } else if flags & rsaSHA256Flag != 0 {
                (algorithm, name) = (.rsaSignatureMessagePKCS1v15SHA256, "rsa-sha2-256")
            } else {
                (algorithm, name) = (.rsaSignatureMessagePKCS1v15SHA1, "ssh-rsa")
            }
            let key = try rsaKey(parts)
            var error: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(key, algorithm, data as CFData, &error) as Data? else {
                throw VaultError.keyMalformed
            }
            writer.writeString(name)
            writer.writeString(Array(signature))
        }
        return Data(writer.bytes)
    }

    /// ECDSA: string(mpint r || mpint s) from CryptoKit's fixed-width r||s.
    static func ecdsaSignature(_ raw: Data, scalarLength: Int) -> [UInt8] {
        let bytes = Array(raw)
        var inner = SSHWriter()
        inner.writeMPInt(Array(bytes.prefix(scalarLength)))
        inner.writeMPInt(Array(bytes.suffix(scalarLength)))
        return inner.bytes
    }

    /// Builds a Security-framework RSA key from OpenSSH components (PKCS#1 DER).
    static func rsaKey(_ parts: RSAComponents) throws -> SecKey {
        // p or q of 0 or 1 (a broken or crafted key) would underflow in minusOne().
        let p = BigUInt(bytes: Array(parts.p)), q = BigUInt(bytes: Array(parts.q))
        guard !p.minusOneUnderflows, !q.minusOneUnderflows, !parts.privateExponent.isEmpty else {
            throw VaultError.keyMalformed
        }
        let d = BigUInt(bytes: Array(parts.privateExponent))
        let dp = d.mod(BigUInt(bytes: Array(parts.p)).minusOne())
        let dq = d.mod(BigUInt(bytes: Array(parts.q)).minusOne())
        let der = DER.sequence([
            DER.integer([0]),
            DER.integer(Array(parts.modulus)),
            DER.integer(Array(parts.publicExponent)),
            DER.integer(Array(parts.privateExponent)),
            DER.integer(Array(parts.p)),
            DER.integer(Array(parts.q)),
            DER.integer(dp.bytes),
            DER.integer(dq.bytes),
            DER.integer(Array(parts.iqmp)),
        ])
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(Data(der) as CFData, attributes as CFDictionary, &error) else {
            throw VaultError.keyMalformed
        }
        return key
    }
}

/// Minimal DER writer for PKCS#1.
enum DER {
    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func integer(_ magnitude: [UInt8]) -> [UInt8] {
        var value = Array(magnitude.drop(while: { $0 == 0 }))
        if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return [0x02] + length(value.count) + value
    }

    static func sequence(_ items: [[UInt8]]) -> [UInt8] {
        let body = items.flatMap { $0 }
        return [0x30] + length(body.count) + body
    }
}

/// Just enough unsigned big-integer arithmetic for RSA CRT exponents (d mod (p-1)).
struct BigUInt: Equatable {
    /// Little-endian 32-bit limbs, no trailing zero limbs.
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    /// True for 0 and 1: "minus one" would underflow or leave a zero modulus.
    var minusOneUnderflows: Bool { bitWidth <= 1 }

    init(bytes: [UInt8]) {
        var limbs: [UInt32] = []
        var index = bytes.count
        while index > 0 {
            let start = max(0, index - 4)
            var limb: UInt32 = 0
            for byte in bytes[start..<index] { limb = (limb << 8) | UInt32(byte) }
            limbs.append(limb)
            index = start
        }
        self.init(limbs: limbs)
    }

    var bytes: [UInt8] {
        var result: [UInt8] = []
        for limb in limbs.reversed() {
            result += [UInt8(limb >> 24), UInt8((limb >> 16) & 0xFF), UInt8((limb >> 8) & 0xFF), UInt8(limb & 0xFF)]
        }
        let trimmed = Array(result.drop(while: { $0 == 0 }))
        return trimmed.isEmpty ? [0] : trimmed
    }

    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func bit(_ index: Int) -> Bool {
        let limb = index / 32
        return limb < limbs.count && (limbs[limb] >> UInt32(index % 32)) & 1 == 1
    }

    func minusOne() -> BigUInt {
        var result = limbs
        for index in result.indices {
            if result[index] > 0 {
                result[index] -= 1
                break
            }
            result[index] = UInt32.max
        }
        return BigUInt(limbs: result)
    }

    /// Binary long division remainder.
    func mod(_ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.limbs.isEmpty, "division by zero")
        var remainder = BigUInt(limbs: [])
        for index in stride(from: bitWidth - 1, through: 0, by: -1) {
            remainder.shiftLeftOne(setting: bit(index))
            if remainder >= modulus { remainder.subtract(modulus) }
        }
        return remainder
    }

    private mutating func shiftLeftOne(setting lowBit: Bool) {
        var carry: UInt32 = lowBit ? 1 : 0
        for index in limbs.indices {
            let next = limbs[index] >> 31
            limbs[index] = (limbs[index] << 1) | carry
            carry = next
        }
        if carry != 0 { limbs.append(carry) }
    }

    private mutating func subtract(_ other: BigUInt) {
        var borrow: Int64 = 0
        for index in limbs.indices {
            var value = Int64(limbs[index]) - borrow - Int64(index < other.limbs.count ? other.limbs[index] : 0)
            if value < 0 {
                value += 1 << 32
                borrow = 1
            } else {
                borrow = 0
            }
            limbs[index] = UInt32(value)
        }
        normalize()
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    static func >= (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.limbs.count != rhs.limbs.count { return lhs.limbs.count > rhs.limbs.count }
        for index in stride(from: lhs.limbs.count - 1, through: 0, by: -1) where lhs.limbs[index] != rhs.limbs[index] {
            return lhs.limbs[index] > rhs.limbs[index]
        }
        return true
    }
}
