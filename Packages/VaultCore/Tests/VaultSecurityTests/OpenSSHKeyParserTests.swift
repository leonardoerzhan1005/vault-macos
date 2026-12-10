import Foundation
import Testing
import VaultModels
@testable import VaultSecurity

struct OpenSSHKeyParserTests {
    struct Fixture: Sendable, CustomTestStringConvertible {
        let name: String
        let plain: String
        let encrypted: String
        let publicLine: String
        let fingerprint: String
        var testDescription: String { name }
    }

    static let fixtures: [Fixture] = [
        Fixture(name: "ed25519", plain: KeyFixtures.ed25519Plain, encrypted: KeyFixtures.ed25519Encrypted,
                publicLine: KeyFixtures.ed25519Public, fingerprint: KeyFixtures.ed25519Fingerprint),
        Fixture(name: "ecdsa-p256", plain: KeyFixtures.ecdsaP256Plain, encrypted: KeyFixtures.ecdsaP256Encrypted,
                publicLine: KeyFixtures.ecdsaP256Public, fingerprint: KeyFixtures.ecdsaP256Fingerprint),
        Fixture(name: "ecdsa-p384", plain: KeyFixtures.ecdsaP384Plain, encrypted: KeyFixtures.ecdsaP384Encrypted,
                publicLine: KeyFixtures.ecdsaP384Public, fingerprint: KeyFixtures.ecdsaP384Fingerprint),
        Fixture(name: "rsa-2048", plain: KeyFixtures.rsa2048Plain, encrypted: KeyFixtures.rsa2048Encrypted,
                publicLine: KeyFixtures.rsa2048Public, fingerprint: KeyFixtures.rsa2048Fingerprint),
    ]

    @Test(arguments: fixtures)
    func parsesUnencrypted(_ fixture: Fixture) throws {
        #expect(try OpenSSHKeyParser.isEncrypted(fixture.plain) == false)
        let key = try OpenSSHKeyParser.parse(fixture.plain, passphrase: nil)
        #expect(key.publicKey.openSSHLine == fixture.publicLine)
        #expect(key.publicKey.fingerprint == fixture.fingerprint)
    }

    @Test(arguments: fixtures)
    func parsesEncrypted(_ fixture: Fixture) throws {
        #expect(try OpenSSHKeyParser.isEncrypted(fixture.encrypted))
        let plain = try OpenSSHKeyParser.parse(fixture.plain, passphrase: nil)
        let decrypted = try OpenSSHKeyParser.parse(fixture.encrypted, passphrase: KeyFixtures.passphrase)
        #expect(decrypted.material == plain.material)
        #expect(decrypted.publicKey.fingerprint == fixture.fingerprint)
    }

    @Test func wrongPassphrase() {
        #expect(throws: VaultError.keyPassphraseWrong) {
            try OpenSSHKeyParser.parse(KeyFixtures.ed25519Encrypted, passphrase: "nope")
        }
        #expect(throws: VaultError.keyPassphraseRequired) {
            try OpenSSHKeyParser.parse(KeyFixtures.ed25519Encrypted, passphrase: nil)
        }
    }

    @Test func rejectsGarbageAndLegacyFormats() {
        #expect(throws: VaultError.keyMalformed) {
            try OpenSSHKeyParser.parse("hello", passphrase: nil)
        }
        #expect(throws: (any Error).self) {
            try OpenSSHKeyParser.parse("-----BEGIN RSA PRIVATE KEY-----\nAAAA\n-----END RSA PRIVATE KEY-----", passphrase: nil)
        }
    }

    @Test func materialKinds() throws {
        let ed = try OpenSSHKeyParser.parse(KeyFixtures.ed25519Plain, passphrase: nil)
        guard case .ed25519(let seed) = ed.material else { Issue.record("not ed25519"); return }
        #expect(seed.count == 32)
        let ec = try OpenSSHKeyParser.parse(KeyFixtures.ecdsaP256Plain, passphrase: nil)
        guard case .ecdsa(.p256, let scalar) = ec.material else { Issue.record("not p256"); return }
        #expect(scalar.count == 32)
        let rsa = try OpenSSHKeyParser.parse(KeyFixtures.rsa2048Plain, passphrase: nil)
        guard case .rsa(let parts) = rsa.material else { Issue.record("not rsa"); return }
        #expect(parts.modulus.count == 256)
    }
}

struct OpenSSHKeyWriterTests {
    @Test func rsaRoundTrip() throws {
        let parsed = try OpenSSHKeyParser.parse(KeyFixtures.rsa2048Plain, passphrase: nil)
        guard case .rsa(let parts) = parsed.material else { Issue.record("not rsa"); return }
        #expect(OpenSSHKeyWriter.rsaPublicBlob(parts) == parsed.publicKey.blob)
        let file = OpenSSHKeyWriter.unencryptedRSAFile(parts)
        let reparsed = try OpenSSHKeyParser.parse(file, passphrase: nil)
        #expect(reparsed.material == parsed.material)
        #expect(reparsed.publicKey.fingerprint == KeyFixtures.rsa2048Fingerprint)
    }
}
