import Foundation
import Testing
import VaultModels
@testable import VaultSecurity

struct KeychainServiceTests {
    @Test func storeReadRemove() throws {
        let keychain = InMemoryKeychain()
        let id = UUID()
        let key = SecretKey(owner: id, kind: .password)
        #expect(try keychain.read(key, context: nil) == nil)
        try keychain.store(Data("s3cret".utf8), for: key, protection: .userPresence)
        #expect(try keychain.read(key, context: nil) == Data("s3cret".utf8))
        try keychain.store(Data("new".utf8), for: key, protection: .userPresence)
        #expect(try keychain.read(key, context: nil) == Data("new".utf8))
        try keychain.remove(key)
        #expect(try keychain.read(key, context: nil) == nil)
    }

    @Test func removeAllForOwnerKeepsOthers() throws {
        let keychain = InMemoryKeychain()
        let a = UUID(), b = UUID()
        try keychain.store(Data([1]), for: SecretKey(owner: a, kind: .password), protection: .userPresence)
        try keychain.store(Data([2]), for: SecretKey(owner: a, kind: .privateKey), protection: .userPresence)
        try keychain.store(Data([3]), for: SecretKey(owner: b, kind: .password), protection: .userPresence)
        try keychain.removeAll(owner: a)
        #expect(keychain.count == 1)
        #expect(try keychain.read(SecretKey(owner: b, kind: .password), context: nil) == Data([3]))
    }

    @Test func protectedItemsNeedContext() throws {
        let keychain = InMemoryKeychain()
        keychain.requireContextForProtectedItems = true
        let key = SecretKey(owner: UUID(), kind: .password)
        try keychain.store(Data([9]), for: key, protection: .userPresence)
        #expect(throws: VaultError.authenticationCancelled) { try keychain.read(key, context: nil) }
        let unlocked = SecretKey(owner: UUID(), kind: .secureEnclaveKey)
        try keychain.store(Data([7]), for: unlocked, protection: .whenUnlocked)
        #expect(try keychain.read(unlocked, context: nil) == Data([7]))
    }

    @Test func accountNamesAreStable() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        #expect(SecretKey(owner: id, kind: .password).account == "11111111-2222-3333-4444-555555555555.password")
    }

    @Test func keyStoreImportsIntoKeychain() async throws {
        let keychain = InMemoryKeychain()
        let store = KeyStore(keychain: keychain, gate: BiometricGate())
        let info = try await store.importOpenSSHKey(
            contents: KeyFixtures.ed25519Encrypted, passphrase: KeyFixtures.passphrase, name: "laptop")
        #expect(info.algorithm == "ssh-ed25519")
        #expect(info.fingerprint == KeyFixtures.ed25519Fingerprint)
        #expect(info.publicKey.openSSHLine.hasSuffix(" laptop"))
        let stored = try #require(try keychain.read(SecretKey(owner: info.id, kind: .privateKey), context: nil))
        let material = try JSONDecoder().decode(SSHPrivateKeyMaterial.self, from: stored)
        guard case .ed25519 = material else { Issue.record("wrong material"); return }
        try await store.delete(info.id)
        #expect(keychain.count == 0)
    }
}
