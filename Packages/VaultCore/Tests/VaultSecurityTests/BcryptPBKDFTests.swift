import Foundation
import Testing
@testable import VaultSecurity

/// Expected values come from the reference implementation (pyca/bcrypt `bcrypt.kdf`).
struct BcryptPBKDFTests {
    @Test(arguments: [
        ("password", Array("salt".utf8), 48, 4,
         "5ba4bfc60c7ac272931458407f4c1c4936ea356c55125c5a279b791d65bf9842d49d7e1b572a9052715ebfa9421e7e94"),
        ("correct horse", Array(0..<16), 48, 16,
         "6bd628cd9202c5d0cb3e47dc1332be0162d3d4262dac8dac9f00998434479f36930c217fd05e33a7e77e207f680659d2"),
        ("x", [UInt8](repeating: 0, count: 16), 32, 1,
         "349ff9f8c8ed69fd30778ddf180a8579d46078c75938a0e1223a7d88ffdb9a65"),
    ] as [(String, [UInt8], Int, Int, String)])
    func matchesReference(password: String, salt: [UInt8], length: Int, rounds: Int, expected: String) {
        let key = BcryptPBKDF.deriveKey(password: Array(password.utf8), salt: salt, keyLength: length, rounds: rounds)
        #expect(key.map { String(format: "%02x", $0) }.joined() == expected)
    }
}
