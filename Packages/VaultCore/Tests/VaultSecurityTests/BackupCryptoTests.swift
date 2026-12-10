import Foundation
import Testing
import VaultModels
@testable import VaultSecurity

struct BackupCryptoTests {
    // The minimum accepted by `decrypt`; keeps tests fast. Production uses 600 000.
    let iterations = 100_000

    @Test func roundTrip() throws {
        let plaintext = Data("hello vault".utf8)
        let sealed = try BackupCrypto.encrypt(plaintext, password: "pw", iterations: iterations)
        #expect(try BackupCrypto.decrypt(sealed, password: "pw") == plaintext)
    }

    @Test func randomSaltEveryTime() throws {
        let a = try BackupCrypto.encrypt(Data([1]), password: "pw", iterations: iterations)
        let b = try BackupCrypto.encrypt(Data([1]), password: "pw", iterations: iterations)
        let ea = try JSONDecoder().decode(BackupCrypto.Envelope.self, from: a)
        let eb = try JSONDecoder().decode(BackupCrypto.Envelope.self, from: b)
        #expect(ea.salt != eb.salt)
        #expect(ea.salt.count == 16)
    }

    @Test func wrongPasswordAndTampering() throws {
        let sealed = try BackupCrypto.encrypt(Data("x".utf8), password: "right", iterations: iterations)
        #expect(throws: VaultError.backupPasswordWrong) { try BackupCrypto.decrypt(sealed, password: "wrong") }

        var envelope = try JSONDecoder().decode(BackupCrypto.Envelope.self, from: sealed)
        envelope.sealed[envelope.sealed.count - 1] ^= 0xFF
        let tampered = try JSONEncoder().encode(envelope)
        #expect(throws: VaultError.backupPasswordWrong) { try BackupCrypto.decrypt(tampered, password: "right") }
    }

    @Test func rejectsWeakOrUnknownEnvelopes() throws {
        #expect(throws: VaultError.backupCorrupted) { try BackupCrypto.decrypt(Data("{}".utf8), password: "pw") }
        var envelope = try JSONDecoder().decode(
            BackupCrypto.Envelope.self,
            from: try BackupCrypto.encrypt(Data([1]), password: "pw", iterations: iterations))
        envelope.iterations = 1000
        let weak = try JSONEncoder().encode(envelope)
        #expect(throws: VaultError.backupCorrupted) { try BackupCrypto.decrypt(weak, password: "pw") }
    }

    @Test func defaultIterationsMatchSpec() {
        #expect(BackupCrypto.defaultIterations == 600_000)
    }
}
