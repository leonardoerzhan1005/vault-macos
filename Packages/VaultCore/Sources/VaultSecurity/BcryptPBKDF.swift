import CryptoKit
import Foundation

/// bcrypt_pbkdf as used by OpenSSH ("openssh-key-v1" with kdfname "bcrypt").
/// Port of OpenBSD's bcrypt_pbkdf.c; verified against the reference implementation in tests.
public enum BcryptPBKDF {
    private static let hashSize = 32
    private static let magic = Array("OxychromaticBlowfishSwatDynamite".utf8)

    public static func deriveKey(password: [UInt8], salt: [UInt8], keyLength: Int, rounds: Int) -> [UInt8] {
        precondition(rounds >= 1 && keyLength > 0 && keyLength <= hashSize * hashSize)
        let stride = (keyLength + hashSize - 1) / hashSize
        var amount = (keyLength + stride - 1) / stride
        let sha2pass = Array(SHA512.hash(data: password))
        var key = [UInt8](repeating: 0, count: keyLength)
        var remaining = keyLength
        var count: UInt32 = 1

        while remaining > 0 {
            var countSalt = salt
            countSalt += [UInt8(count >> 24), UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)]
            var sha2salt = Array(SHA512.hash(data: countSalt))
            var tmp = hash(sha2pass: sha2pass, sha2salt: sha2salt)
            var out = tmp
            if rounds > 1 {
                for _ in 1..<rounds {
                    sha2salt = Array(SHA512.hash(data: tmp))
                    tmp = hash(sha2pass: sha2pass, sha2salt: sha2salt)
                    for k in 0..<out.count { out[k] ^= tmp[k] }
                }
            }
            amount = min(amount, remaining)
            var i = 0
            while i < amount {
                let dest = i * stride + Int(count - 1)
                if dest >= keyLength { break }
                key[dest] = out[i]
                i += 1
            }
            remaining -= i
            count += 1
        }
        return key
    }

    static func hash(sha2pass: [UInt8], sha2salt: [UInt8]) -> [UInt8] {
        let state = BlowfishState()
        sha2pass.withUnsafeBufferPointer { pass in
            sha2salt.withUnsafeBufferPointer { salt in
                state.expand(data: salt, key: pass)
                for _ in 0..<64 {
                    state.expand0(key: salt)
                    state.expand0(key: pass)
                }
            }
        }
        var cdata = [UInt32](repeating: 0, count: 8)
        for i in 0..<8 {
            let b = magic[(i * 4)..<(i * 4 + 4)].map(UInt32.init)
            cdata[i] = (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]
        }
        for _ in 0..<64 {
            var k = 0
            while k < 8 {
                var l = cdata[k], r = cdata[k + 1]
                state.encipher(&l, &r)
                cdata[k] = l
                cdata[k + 1] = r
                k += 2
            }
        }
        var out = [UInt8](repeating: 0, count: hashSize)
        for i in 0..<8 {
            out[4 * i + 3] = UInt8(cdata[i] >> 24)
            out[4 * i + 2] = UInt8((cdata[i] >> 16) & 0xFF)
            out[4 * i + 1] = UInt8((cdata[i] >> 8) & 0xFF)
            out[4 * i] = UInt8(cdata[i] & 0xFF)
        }
        return out
    }
}
