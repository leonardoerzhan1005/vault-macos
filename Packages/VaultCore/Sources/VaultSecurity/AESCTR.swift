import CommonCrypto
import Foundation
import VaultModels

/// AES in CTR mode (big-endian counter), used by OpenSSH private key files ("aes256-ctr").
enum AESCTR {
    static func crypt(_ input: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
        guard [16, 24, 32].contains(key.count), iv.count == kCCBlockSizeAES128 else { throw VaultError.keyMalformed }
        var cryptor: CCCryptorRef?
        var status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding), ivPtr.baseAddress, keyPtr.baseAddress, key.count,
                    nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), let cryptor else { throw VaultError.keyMalformed }
        defer { CCCryptorRelease(cryptor) }
        var output = [UInt8](repeating: 0, count: input.count)
        var moved = 0
        status = input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                CCCryptorUpdate(cryptor, inPtr.baseAddress, input.count, outPtr.baseAddress, outPtr.count, &moved)
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), moved == input.count else { throw VaultError.keyMalformed }
        return output
    }
}
