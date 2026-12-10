import Foundation
import VaultModels

public enum HostKeyVerdict: Sendable, Equatable {
    /// Same key as stored before.
    case trusted
    /// First connection to this host:port.
    case unknown
    /// A different key than the one stored: possible man-in-the-middle.
    case changed(previousFingerprint: String)
}

/// The app's own known_hosts (OpenSSH format, hashed hosts not used), independent of ~/.ssh.
/// Lines: "host keytype base64" for port 22, "[host]:port keytype base64" otherwise.
public actor KnownHostsStore {
    private let fileURL: URL
    private var entries: [String: [SSHPublicKey]]?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(appGroup: String? = AppIdentifiers.appGroup) -> URL {
        let fm = FileManager.default
        let base: URL
        if let appGroup, let group = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroup) {
            base = group.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        } else {
            base = URL.applicationSupportDirectory.appending(path: "Vault", directoryHint: .isDirectory)
        }
        return base.appending(path: "known_hosts")
    }

    public static func hostKey(host: String, port: Int) -> String {
        port == 22 ? host.lowercased() : "[\(host.lowercased())]:\(port)"
    }

    public func verdict(host: String, port: Int, key: SSHPublicKey) throws -> HostKeyVerdict {
        let known = try load()[Self.hostKey(host: host, port: port)] ?? []
        if known.contains(where: { $0.blob == key.blob }) { return .trusted }
        // Any other key for a host we already know is "changed", including a key of a new
        // type: an attacker can simply offer a type we have not stored yet.
        guard !known.isEmpty else { return .unknown }
        let previous = known.first(where: { $0.keyType == key.keyType }) ?? known[0]
        return .changed(previousFingerprint: previous.fingerprint)
    }

    /// Trusts `key` for host:port (first connection only: a changed key is never trusted
    /// from the connect flow; the user forgets the old entry in Settings first).
    public func trust(host: String, port: Int, key: SSHPublicKey) throws {
        var all = try load()
        let name = Self.hostKey(host: host, port: port)
        var keys = all[name] ?? []
        keys.removeAll { $0.keyType == key.keyType }
        keys.append(SSHPublicKey(blob: key.blob, comment: ""))
        all[name] = keys
        entries = all
        try save(all)
        Log.network.info("Trusted host key for \(name, privacy: .private)")
    }

    public func forget(host: String, port: Int) throws {
        var all = try load()
        all[Self.hostKey(host: host, port: port)] = nil
        entries = all
        try save(all)
    }

    /// Removes one key of a known_hosts entry ("host" or "[host]:port" as listed by `allEntries`).
    public func forget(hostEntry: String, keyType: String) throws {
        var all = try load()
        all[hostEntry]?.removeAll { $0.keyType == keyType }
        if all[hostEntry]?.isEmpty == true { all[hostEntry] = nil }
        entries = all
        try save(all)
    }

    public func allEntries() throws -> [(host: String, key: SSHPublicKey)] {
        try load().sorted { $0.key < $1.key }.flatMap { entry in entry.value.map { (host: entry.key, key: $0) } }
    }

    // MARK: File

    private func load() throws -> [String: [SSHPublicKey]] {
        if let entries { return entries }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = [:]
            return [:]
        }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let parsed = Self.parse(text)
        entries = parsed
        return parsed
    }

    private func save(_ all: [String: [SSHPublicKey]]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.serialize(all).write(to: fileURL, atomically: true, encoding: .utf8)
    }

    static func parse(_ text: String) -> [String: [SSHPublicKey]] {
        var result: [String: [SSHPublicKey]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, let blob = Data(base64Encoded: String(parts[2])) else { continue }
            let key = SSHPublicKey(blob: blob, comment: "")
            guard key.keyType == String(parts[1]) else { continue }
            for host in parts[0].split(separator: ",") {
                result[String(host).lowercased(), default: []].append(key)
            }
        }
        return result
    }

    static func serialize(_ all: [String: [SSHPublicKey]]) -> String {
        var lines = ["# Vault known hosts. Managed by the app."]
        for (host, keys) in all.sorted(by: { $0.key < $1.key }) {
            for key in keys { lines.append("\(host) \(key.keyType) \(key.blob.base64EncodedString())") }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

extension SSHPublicKey {
    /// Parses "keytype base64 [comment]" (an OpenSSH public key line).
    public init?(openSSHLine: String) {
        let parts = openSSHLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return nil }
        self.init(blob: blob, comment: parts.count == 3 ? String(parts[2]) : "")
        guard keyType == String(parts[0]) else { return nil }
    }
}
