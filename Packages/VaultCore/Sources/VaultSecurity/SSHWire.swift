import Foundation

/// Reader for the SSH wire encoding (RFC 4251 §5): uint32, string, mpint.
struct SSHReader {
    private let bytes: [UInt8]
    private(set) var offset: Int = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }
    init(_ data: Data) { self.bytes = Array(data) }

    var isAtEnd: Bool { offset >= bytes.count }
    var remaining: [UInt8] { Array(bytes[offset...]) }

    mutating func readBytes(_ count: Int) throws -> [UInt8] {
        guard count >= 0, offset + count <= bytes.count else { throw VaultSecurityError.truncated }
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }

    mutating func readUInt32() throws -> UInt32 {
        let b = try readBytes(4)
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }

    mutating func readString() throws -> [UInt8] {
        let length = try readUInt32()
        guard length <= 1 << 24 else { throw VaultSecurityError.truncated }
        return try readBytes(Int(length))
    }

    mutating func readUTF8() throws -> String {
        guard let s = String(bytes: try readString(), encoding: .utf8) else { throw VaultSecurityError.truncated }
        return s
    }

    /// mpint as unsigned big-endian magnitude without leading zero bytes.
    mutating func readMPInt() throws -> [UInt8] {
        let raw = try readString()
        return Array(raw.drop(while: { $0 == 0 }))
    }
}

/// Writer for the SSH wire encoding.
struct SSHWriter {
    private(set) var bytes: [UInt8] = []

    mutating func write(_ value: UInt32) {
        bytes += [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }

    mutating func writeString(_ value: [UInt8]) {
        write(UInt32(value.count))
        bytes += value
    }

    mutating func writeString(_ value: String) { writeString(Array(value.utf8)) }

    mutating func writeByte(_ value: UInt8) { bytes.append(value) }

    /// mpint from an unsigned big-endian magnitude.
    mutating func writeMPInt(_ magnitude: [UInt8]) {
        var m = Array(magnitude.drop(while: { $0 == 0 }))
        if let first = m.first, first & 0x80 != 0 { m.insert(0, at: 0) }
        writeString(m)
    }
}

enum VaultSecurityError: Error {
    case truncated
}
