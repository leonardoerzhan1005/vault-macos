import Foundation
import Testing
@testable import VaultSecurity

struct KnownHostsStoreTests {
    func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "known_hosts-\(UUID().uuidString)")
    }

    let ed = SSHPublicKey(openSSHLine: KeyFixtures.ed25519Public)!
    let ec = SSHPublicKey(openSSHLine: KeyFixtures.ecdsaP256Public)!

    @Test func firstSightingThenTrusted() async throws {
        let store = KnownHostsStore(fileURL: tempURL())
        #expect(try await store.verdict(host: "Example.com", port: 22, key: ed) == .unknown)
        try await store.trust(host: "example.com", port: 22, key: ed)
        #expect(try await store.verdict(host: "EXAMPLE.com", port: 22, key: ed) == .trusted)
        #expect(try await store.verdict(host: "example.com", port: 2222, key: ed) == .unknown)
    }

    @Test func changedKeyIsDetectedAndPersisted() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try await KnownHostsStore(fileURL: url).trust(host: "h", port: 2222, key: ed)
        let reloaded = KnownHostsStore(fileURL: url)
        let other = try OpenSSHKeyParser.parse(KeyFixtures.ed25519Plain, passphrase: nil).publicKey
        #expect(try await reloaded.verdict(host: "h", port: 2222, key: ed) == .trusted)
        // Another key for the same host = changed, whatever its type.
        let fake = SSHPublicKey(blob: other.blob + Data([0]), comment: "")
        if case .changed(let fp) = try await reloaded.verdict(host: "h", port: 2222, key: fake) {
            #expect(fp == ed.fingerprint)
        } else {
            Issue.record("expected .changed")
        }
        if case .changed(let fp) = try await reloaded.verdict(host: "h", port: 2222, key: ec) {
            #expect(fp == ed.fingerprint)
        } else {
            Issue.record("a new key type for a known host must count as changed")
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("[h]:2222 ssh-ed25519 "))
    }

    @Test func parsesOpenSSHFormat() {
        let text = """
        # comment
        github.com,140.82.121.4 \(KeyFixtures.ed25519Public)
        [10.0.0.1]:2222 \(KeyFixtures.ecdsaP256Public)
        garbage line
        """
        let parsed = KnownHostsStore.parse(text)
        #expect(parsed["github.com"]?.count == 1)
        #expect(parsed["140.82.121.4"]?.count == 1)
        #expect(parsed["[10.0.0.1]:2222"]?.first?.keyType == "ecdsa-sha2-nistp256")
        #expect(parsed.count == 3)
    }

    @Test func forgetsOneKeyOfAnEntry() async throws {
        let store = KnownHostsStore(fileURL: tempURL())
        try await store.trust(host: "h", port: 2222, key: ed)
        try await store.trust(host: "h", port: 2222, key: ec)
        try await store.forget(hostEntry: "[h]:2222", keyType: ed.keyType)
        #expect(try await store.verdict(host: "h", port: 2222, key: ed) != .trusted)
        #expect(try await store.verdict(host: "h", port: 2222, key: ec) == .trusted)
        try await store.forget(hostEntry: "[h]:2222", keyType: ec.keyType)
        #expect(try await store.allEntries().isEmpty)
    }
}
