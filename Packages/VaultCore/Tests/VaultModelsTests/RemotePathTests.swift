import Testing
@testable import VaultModels

struct RemotePathTests {
    @Test func normalizes() {
        #expect(RemotePath("").string == "/")
        #expect(RemotePath("var//log/").string == "/var/log")
        #expect(RemotePath("/var/./log/../www").string == "/var/www")
        #expect(RemotePath("/../..").string == "/")
    }

    @Test func navigation() {
        let path = RemotePath("/home/user/site")
        #expect(path.parent == RemotePath("/home/user"))
        #expect(path.lastComponent == "site")
        #expect(RemotePath.root.parent == .root)
        #expect(RemotePath.root.appending("etc") == RemotePath("/etc"))
        #expect(path.ancestry.map(\.string) == ["/", "/home", "/home/user", "/home/user/site"])
    }

    @Test func permissions() {
        let perms = FilePermissions(rawValue: 0o755)
        #expect(perms.description == "rwxr-xr-x")
        #expect(perms.octal == "755")
        #expect(FilePermissions(octal: "644")?.description == "rw-r--r--")
        #expect(FilePermissions(octal: "999") == nil)
        var p = FilePermissions(rawValue: 0o600)
        p.set(0o044, true)
        #expect(p.octal == "644")
        #expect(FilePermissions(rawValue: 0o7).octal == "007")
    }
}
