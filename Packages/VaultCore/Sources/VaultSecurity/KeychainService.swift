import Foundation
import LocalAuthentication
import Security
import VaultModels

public enum SecretKind: String, Sendable, CaseIterable {
    case password
    case passphrase
    case privateKey
    case secureEnclaveKey
    /// The background-monitoring key (can only run the check script on servers).
    case monitorKey
}

/// Address of one secret: owner (connection or key UUID) + kind.
public struct SecretKey: Hashable, Sendable {
    public let owner: UUID
    public let kind: SecretKind

    public init(owner: UUID, kind: SecretKind) {
        self.owner = owner
        self.kind = kind
    }

    var account: String { "\(owner.uuidString).\(kind.rawValue)" }
}

public enum SecretProtection: Sendable {
    /// Touch ID or the Mac password is needed to read it.
    case userPresence
    /// Readable while the Mac is unlocked (used for Secure Enclave handles, which are useless off-device).
    case whenUnlocked
    /// Readable after the first login since boot, also while the screen is locked. Only
    /// for the monitoring key, which servers restrict to the read-only check script.
    case afterFirstUnlock
}

/// An authenticated LocalAuthentication context that can be reused for ~5 minutes.
public final class AuthContext: @unchecked Sendable {
    public let laContext: LAContext
    public init(_ laContext: LAContext) { self.laContext = laContext }
}

public protocol KeychainService: Sendable {
    func store(_ data: Data, for key: SecretKey, protection: SecretProtection) throws
    /// Returns nil when no such item exists.
    func read(_ key: SecretKey, context: AuthContext?) throws -> Data?
    func remove(_ key: SecretKey) throws
}

extension KeychainService {
    public func removeAll(owner: UUID) throws {
        for kind in SecretKind.allCases { try remove(SecretKey(owner: owner, kind: kind)) }
    }
}

/// Data Protection Keychain, kSecClassGenericPassword, shared access group.
public struct SystemKeychain: KeychainService {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "dev.vault.secrets", accessGroup: String? = AppIdentifiers.keychainAccessGroup) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private func baseQuery(_ key: SecretKey) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func store(_ data: Data, for key: SecretKey, protection: SecretProtection) throws {
        try remove(key)
        var query = baseQuery(key)
        query[kSecValueData as String] = data
        query[kSecAttrLabel as String] = "Vault \(key.kind.rawValue)"
        switch protection {
        case .userPresence:
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &error)
            else {
                Log.keychain.error("SecAccessControlCreateWithFlags failed")
                throw VaultError.keychain(status: errSecParam)
            }
            query[kSecAttrAccessControl as String] = access
        case .whenUnlocked:
            query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .afterFirstUnlock:
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw Self.map(status) }
        Log.keychain.debug("Stored \(key.kind.rawValue, privacy: .public) secret")
    }

    public func read(_ key: SecretKey, context: AuthContext?) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context { query[kSecUseAuthenticationContext as String] = context.laContext }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Self.map(status) }
        return result as? Data
    }

    public func remove(_ key: SecretKey) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.map(status) }
    }

    static func map(_ status: OSStatus) -> VaultError {
        switch status {
        case errSecUserCanceled: .authenticationCancelled
        case errSecAuthFailed: .authenticationFailed
        case errSecMissingEntitlement: .keychainMissingEntitlement
        case errSecInteractionNotAllowed: .vaultLocked
        default: .keychain(status: status)
        }
    }
}

/// In-memory keychain for tests and SwiftUI previews.
public final class InMemoryKeychain: KeychainService, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SecretKey: (Data, SecretProtection)] = [:]
    /// When true, reads of `.userPresence` items without a context fail like a cancelled prompt.
    public var requireContextForProtectedItems = false

    public init() {}

    public func store(_ data: Data, for key: SecretKey, protection: SecretProtection) throws {
        lock.withLock { items[key] = (data, protection) }
    }

    public func read(_ key: SecretKey, context: AuthContext?) throws -> Data? {
        try lock.withLock {
            guard let entry = items[key] else { return nil }
            if entry.1 == .userPresence, requireContextForProtectedItems, context == nil {
                throw VaultError.authenticationCancelled
            }
            return entry.0
        }
    }

    public func remove(_ key: SecretKey) throws {
        _ = lock.withLock { items.removeValue(forKey: key) }
    }

    public var count: Int { lock.withLock { items.count } }
}
