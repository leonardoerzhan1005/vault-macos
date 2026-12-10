import CryptoKit
import Foundation
import Security
import Testing
@testable import VaultSecurity

struct SSHSignerTests {
    let message = Data("session id and userauth request".utf8)

    /// Splits "string(algorithm) string(signature)".
    func split(_ blob: Data) throws -> (String, [UInt8]) {
        var reader = SSHReader(blob)
        return (try reader.readUTF8(), try reader.readString())
    }

    @Test func brokenRSAPrimesAreRejectedNotCrashing() {
        #expect(BigUInt(bytes: []).minusOneUnderflows)
        #expect(BigUInt(bytes: [1]).minusOneUnderflows)
        #expect(!BigUInt(bytes: [3]).minusOneUnderflows)
    }

    @Test func ed25519() throws {
        let key = Curve25519.Signing.PrivateKey()
        let blob = try SSHSigner.sign(message, with: .ed25519(seed: key.rawRepresentation))
        let (algorithm, signature) = try split(blob)
        #expect(algorithm == "ssh-ed25519")
        #expect(key.publicKey.isValidSignature(Data(signature), for: message))
    }

    @Test func ecdsaP256AndP384() throws {
        let p256 = P256.Signing.PrivateKey()
        var (algorithm, inner) = try split(try SSHSigner.sign(message, with: .ecdsa(curve: .p256, privateScalar: p256.rawRepresentation)))
        #expect(algorithm == "ecdsa-sha2-nistp256")
        #expect(p256.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: rawSignature(inner, length: 32)), for: message))

        let p384 = P384.Signing.PrivateKey()
        (algorithm, inner) = try split(try SSHSigner.sign(message, with: .ecdsa(curve: .p384, privateScalar: p384.rawRepresentation)))
        #expect(algorithm == "ecdsa-sha2-nistp384")
        #expect(p384.publicKey.isValidSignature(try P384.Signing.ECDSASignature(rawRepresentation: rawSignature(inner, length: 48)), for: message))
    }

    func rawSignature(_ inner: [UInt8], length: Int) throws -> Data {
        var reader = SSHReader(inner)
        let r = try reader.readMPInt(), s = try reader.readMPInt()
        func pad(_ value: [UInt8]) -> [UInt8] { [UInt8](repeating: 0, count: length - value.count) + value }
        return Data(pad(r) + pad(s))
    }

    @Test func rsaSHA2() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        var error: Unmanaged<CFError>?
        let secKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, &error))
        let der = try #require(SecKeyCopyExternalRepresentation(secKey, &error) as Data?)
        let ints = try DERReader.integers(Array(der))
        #expect(ints.count == 9)
        let parts = RSAComponents(
            modulus: Data(ints[1]), publicExponent: Data(ints[2]), privateExponent: Data(ints[3]),
            iqmp: Data(ints[8]), p: Data(ints[4]), q: Data(ints[5]))

        // CRT exponents computed by our big-integer code match the Security framework's.
        let d = BigUInt(bytes: ints[3])
        #expect(d.mod(BigUInt(bytes: ints[4]).minusOne()).bytes == Array(ints[6].drop(while: { $0 == 0 })))
        #expect(d.mod(BigUInt(bytes: ints[5]).minusOne()).bytes == Array(ints[7].drop(while: { $0 == 0 })))

        let publicKey = try #require(SecKeyCopyPublicKey(secKey))
        for (flags, name, algorithm) in [
            (SSHSigner.rsaSHA256Flag, "rsa-sha2-256", SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256),
            (SSHSigner.rsaSHA512Flag, "rsa-sha2-512", SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA512),
        ] {
            let (algorithmName, signature) = try split(try SSHSigner.sign(message, with: .rsa(parts), flags: flags))
            #expect(algorithmName == name)
            #expect(SecKeyVerifySignature(publicKey, algorithm, message as CFData, Data(signature) as CFData, &error))
        }
    }

    @Test func bigIntegerRemainder() {
        let a = BigUInt(bytes: [0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05])  // 2^64 + 5
        #expect(a.mod(BigUInt(bytes: [0x0B])).bytes == [0x0A])  // 2^64 ≡ 5 (mod 11)
        #expect(BigUInt(bytes: [0x10, 0x00]).minusOne().bytes == [0x0F, 0xFF])
        #expect(BigUInt(bytes: [0x00, 0x05]).mod(BigUInt(bytes: [0x05])).bytes == [0x00])
    }
}

/// Reads the INTEGERs of a DER SEQUENCE (PKCS#1 RSAPrivateKey).
enum DERReader {
    struct Malformed: Error {}

    static func integers(_ bytes: [UInt8]) throws -> [[UInt8]] {
        var index = 0
        func length() throws -> Int {
            guard index < bytes.count else { throw Malformed() }
            let first = bytes[index]; index += 1
            if first < 0x80 { return Int(first) }
            var value = 0
            for _ in 0..<Int(first & 0x7F) {
                guard index < bytes.count else { throw Malformed() }
                value = (value << 8) | Int(bytes[index]); index += 1
            }
            return value
        }
        guard bytes.first == 0x30 else { throw Malformed() }
        index = 1
        _ = try length()
        var result: [[UInt8]] = []
        while index < bytes.count {
            guard bytes[index] == 0x02 else { throw Malformed() }
            index += 1
            let count = try length()
            result.append(Array(bytes[index..<(index + count)]))
            index += count
        }
        return result
    }
}
