import Foundation
import Testing
import VaultModels
import VaultSecurity
@testable import VaultImport

struct BackupArchiveTests {
    @Test func sealAndOpen() throws {
        let folderID = UUID()
        let archive = BackupArchive(
            folders: [.init(id: folderID, name: "Work", sortIndex: 0)],
            connections: [.init(
                id: UUID(), name: "web", host: "web.example.com", port: 22, username: "deploy",
                authType: .password, keyRef: nil, folderID: folderID, tags: ["a"], color: .green,
                notes: "n", isProduction: false, isFavorite: true, remoteStartPath: "/var/www",
                localStartPath: "", password: "pw")],
            keys: [.init(id: UUID(), name: "k", publicKey: "ssh-ed25519 AAAA", fingerprint: "SHA256:x",
                         material: .ed25519(seed: Data(repeating: 7, count: 32)))])
        let sealed = try archive.sealed(password: "backup-pass", iterations: 100_000)
        #expect(String(decoding: sealed, as: UTF8.self).contains("deploy") == false)
        let opened = try BackupArchive.open(sealed, password: "backup-pass")
        #expect(opened.connections == archive.connections)
        #expect(opened.keys == archive.keys)
        #expect(throws: VaultError.backupPasswordWrong) { try BackupArchive.open(sealed, password: "nope") }
    }
}
