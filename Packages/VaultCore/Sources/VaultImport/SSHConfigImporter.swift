import Foundation
import VaultModels

/// A connection proposed from ~/.ssh/config, before the user confirms the import.
public struct ConnectionDraft: Sendable, Equatable, Identifiable {
    public var id: String { alias }
    public var alias: String
    public var host: String
    public var port: Int
    public var username: String
    public var authType: AuthType
    /// IdentityFile paths from the config. The key files themselves must be imported separately.
    public var identityFiles: [String]
    public var proxyJump: String?
}

public enum SSHConfigImporter {
    /// Builds drafts for every concrete alias. `defaultUser` is used when no `User` is set.
    public static func drafts(from config: SSHConfig, defaultUser: String) -> [ConnectionDraft] {
        config.concreteAliases.map { alias in
            let resolved = config.resolve(alias)
            let usesAgent = resolved.options["identitiesonly"]?.lowercased() != "yes"
                && resolved.identityFiles.isEmpty
            return ConnectionDraft(
                alias: alias,
                host: resolved.hostName,
                port: resolved.port ?? 22,
                username: resolved.user ?? defaultUser,
                authType: resolved.identityFiles.isEmpty ? (usesAgent ? .agent : .password) : .key,
                identityFiles: resolved.identityFiles,
                proxyJump: resolved.proxyJump)
        }
    }
}
