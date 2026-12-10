import CryptoKit
import Darwin
import Foundation
import Testing
import VaultAgent
import VaultModels
@testable import VaultSecurity

/// Fake provider: one ed25519 key, signs without prompting.
struct TestProvider: AgentKeyProvider {
    let seed: Data
    var publicKey: SSHPublicKey {
        let key = try! Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        var writer = SSHWriter()
        writer.writeString("ssh-ed25519")
        writer.writeString(Array(key.publicKey.rawRepresentation))
        return SSHPublicKey(blob: Data(writer.bytes), comment: "test key")
    }

    func identities() async -> [SSHPublicKey] { [publicKey] }

    func sign(keyBlob: Data, data: Data, flags: UInt32) async throws -> Data {
        guard keyBlob == publicKey.blob else { throw VaultError.keyMalformed }
        return try SSHSigner.sign(data, with: .ed25519(seed: seed), flags: flags)
    }
}

struct SSHAgentServerTests {
    func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(result == 0)
        return fd
    }

    /// Sends one framed request and returns the reply payload (without the length).
    func roundTrip(_ fd: Int32, _ request: Data) throws -> Data {
        let sent = request.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, request.count) }
        try #require(sent == request.count)
        var header = [UInt8](repeating: 0, count: 4)
        try #require(Darwin.read(fd, &header, 4) == 4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        var payload = [UInt8](repeating: 0, count: length)
        var offset = 0
        while offset < length {
            let n = payload.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + offset, length - offset) }
            try #require(n > 0)
            offset += n
        }
        return Data(payload)
    }

    @Test func listsIdentitiesAndSigns() throws {
        let path = "/tmp/vault-agent-\(UInt32.random(in: 0...UInt32.max)).sock"
        let seed = Curve25519.Signing.PrivateKey().rawRepresentation
        let provider = TestProvider(seed: seed)
        let server = SSHAgentServer(socketPath: path, provider: provider)
        try server.start()
        defer { server.stop() }

        var info = stat()
        #expect(lstat(path, &info) == 0 && info.st_mode & 0o777 == 0o600)

        let fd = try connect(path)
        defer { close(fd) }
        let identities = try AgentCodec.parseIdentities(try roundTrip(fd, AgentCodec.request(.requestIdentities)))
        #expect(identities == [provider.publicKey])

        let challenge = Data("sign me".utf8)
        let reply = try roundTrip(fd, AgentCodec.request(.sign(keyBlob: provider.publicKey.blob, data: challenge, flags: 0)))
        var reader = SSHReader(try AgentCodec.parseSignature(reply))
        #expect(try reader.readUTF8() == "ssh-ed25519")
        let signature = Data(try reader.readString())
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        #expect(key.publicKey.isValidSignature(signature, for: challenge))

        // Unknown key and unsupported messages get SSH_AGENT_FAILURE (5).
        let refused = try roundTrip(fd, AgentCodec.request(.sign(keyBlob: Data([1, 2, 3]), data: challenge, flags: 0)))
        #expect(refused == Data([5]))
        #expect(try roundTrip(fd, AgentCodec.request(.unsupported(17))) == Data([5]))
    }
}
