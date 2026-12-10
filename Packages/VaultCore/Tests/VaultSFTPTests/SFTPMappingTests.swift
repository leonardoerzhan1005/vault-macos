@preconcurrency import Citadel
import Foundation
import Testing
import VaultModels
@testable import VaultSFTP

struct SFTPMappingTests {
    @Test func kindsFromMode() {
        #expect(SFTPFileSystem.kind(fromMode: 0o040755) == .directory)
        #expect(SFTPFileSystem.kind(fromMode: 0o100644) == .file)
        #expect(SFTPFileSystem.kind(fromMode: 0o120777) == .symlink)
        #expect(SFTPFileSystem.kind(fromMode: 0o020666) == .other)
        #expect(SFTPFileSystem.kind(fromMode: nil) == .other)
    }

    @Test func rejectsNamesThatLeaveTheFolder() {
        #expect(SFTPFileSystem.isPlainName("index.html"))
        #expect(SFTPFileSystem.isPlainName("..hidden"))
        for bad in ["", ".", "..", "a/b", "../etc", "x/..", "a\0b"] {
            #expect(!SFTPFileSystem.isPlainName(bad), "\(bad)")
        }
    }

    @Test func itemFromListingEntry() {
        var attributes = SFTPFileAttributes(
            size: 4096,
            accessModificationTime: .init(
                accessTime: Date(timeIntervalSince1970: 0), modificationTime: Date(timeIntervalSince1970: 1_700_000_000)))
        attributes.permissions = 0o100640
        let component = SFTPPathComponent(
            filename: "index.html",
            longname: "-rw-r-----    1 deploy   www-data     4096 Nov 14 22:13 index.html",
            attributes: attributes)
        let item = SFTPFileSystem.item(from: component, in: RemotePath("/var/www"))
        #expect(item.path == RemotePath("/var/www/index.html"))
        #expect(item.kind == .file)
        #expect(item.size == 4096)
        #expect(item.owner == "deploy")
        #expect(item.group == "www-data")
        #expect(item.permissions?.description == "rw-r-----")
        #expect(item.modified == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func authMethodsForEveryKeyType() throws {
        let password = try SSHSession.authenticationMethod(for: .password("x"), username: "u")
        _ = password
        let seed = Data(repeating: 1, count: 32)
        _ = try SSHSession.authenticationMethod(for: .privateKey(.ed25519(seed: seed)), username: "u")
        _ = try SSHSession.authenticationMethod(
            for: .privateKey(.ecdsa(curve: .p256, privateScalar: Data(repeating: 2, count: 32))), username: "u")
    }
}
