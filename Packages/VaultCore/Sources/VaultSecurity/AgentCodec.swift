import Foundation

/// The ssh-agent wire protocol (draft-miller-ssh-agent): framing and the few messages
/// Vault answers. Everything else gets SSH_AGENT_FAILURE.
public enum AgentRequest: Equatable, Sendable {
    case requestIdentities
    case sign(keyBlob: Data, data: Data, flags: UInt32)
    case unsupported(UInt8)
}

public enum AgentCodec {
    static let failure: UInt8 = 5
    static let requestIdentities: UInt8 = 11
    static let identitiesAnswer: UInt8 = 12
    static let signRequest: UInt8 = 13
    static let signResponse: UInt8 = 14
    /// Requests larger than this are refused (OpenSSH uses the same limit).
    public static let maxMessageLength = 256 * 1024

    public static func parse(_ payload: Data) throws -> AgentRequest {
        guard let type = payload.first else { throw VaultSecurityError.truncated }
        var reader = SSHReader(Array(payload.dropFirst()))
        switch type {
        case requestIdentities:
            return .requestIdentities
        case signRequest:
            let blob = try reader.readString()
            let data = try reader.readString()
            var flags: UInt32 = 0
            if !reader.isAtEnd { flags = try reader.readUInt32() }
            return .sign(keyBlob: Data(blob), data: Data(data), flags: flags)
        default:
            return .unsupported(type)
        }
    }

    public static func identities(_ keys: [SSHPublicKey]) -> Data {
        var writer = SSHWriter()
        writer.writeByte(identitiesAnswer)
        writer.write(UInt32(keys.count))
        for key in keys {
            writer.writeString(Array(key.blob))
            writer.writeString(key.comment)
        }
        return frame(writer.bytes)
    }

    public static func signature(_ blob: Data) -> Data {
        var writer = SSHWriter()
        writer.writeByte(signResponse)
        writer.writeString(Array(blob))
        return frame(writer.bytes)
    }

    public static var failureMessage: Data { frame([failure]) }

    /// Prefixes a payload with its uint32 length.
    static func frame(_ payload: [UInt8]) -> Data {
        var writer = SSHWriter()
        writer.writeString(payload)
        return Data(writer.bytes)
    }

    /// Builds a request as a client would send it (tests).
    public static func request(_ request: AgentRequest) -> Data {
        var writer = SSHWriter()
        switch request {
        case .requestIdentities:
            writer.writeByte(requestIdentities)
        case .sign(let blob, let data, let flags):
            writer.writeByte(signRequest)
            writer.writeString(Array(blob))
            writer.writeString(Array(data))
            writer.write(flags)
        case .unsupported(let type):
            writer.writeByte(type)
        }
        return frame(writer.bytes)
    }

    /// Reads an identities answer (tests and diagnostics).
    public static func parseIdentities(_ payload: Data) throws -> [SSHPublicKey] {
        guard payload.first == identitiesAnswer else { throw VaultSecurityError.truncated }
        var reader = SSHReader(Array(payload.dropFirst()))
        let count = try reader.readUInt32()
        return try (0..<count).map { _ in
            let blob = try reader.readString()
            let comment = String(decoding: try reader.readString(), as: UTF8.self)
            return SSHPublicKey(blob: Data(blob), comment: comment)
        }
    }

    /// Reads a sign response's signature blob (tests).
    public static func parseSignature(_ payload: Data) throws -> Data {
        guard payload.first == signResponse else { throw VaultSecurityError.truncated }
        var reader = SSHReader(Array(payload.dropFirst()))
        return Data(try reader.readString())
    }
}
