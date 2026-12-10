import Foundation

/// User-facing errors. Every case has a clear message; no secrets ever end up in them.
public enum VaultError: Error, Sendable, Equatable, LocalizedError {
    case authenticationCancelled
    case authenticationFailed
    case biometryUnavailable
    case vaultLocked
    case keychain(status: Int32)
    case keychainMissingEntitlement
    case keyFormatUnsupported(String)
    case keyPassphraseRequired
    case keyPassphraseWrong
    case keyMalformed
    case secureEnclaveUnavailable
    case backupPasswordWrong
    case backupCorrupted
    case importFailed(String)

    public var errorDescription: String? {
        switch self {
        case .authenticationCancelled: "Authentication was cancelled."
        case .authenticationFailed: "Authentication failed."
        case .biometryUnavailable: "Touch ID or a Mac password is not available on this Mac."
        case .vaultLocked: "The vault is locked. Unlock it to continue."
        case .keychain(let status): "Keychain error (\(status))."
        case .keychainMissingEntitlement:
            "The app is not signed with a Keychain access group. Build it with your Development Team."
        case .keyFormatUnsupported(let detail): "Unsupported key format: \(detail)."
        case .keyPassphraseRequired: "This key is protected with a passphrase."
        case .keyPassphraseWrong: "The passphrase is wrong."
        case .keyMalformed: "The key file is damaged or is not an SSH private key."
        case .secureEnclaveUnavailable: "The Secure Enclave is not available on this Mac."
        case .backupPasswordWrong: "Wrong backup password, or the backup was modified."
        case .backupCorrupted: "The backup file is damaged or has an unknown format."
        case .importFailed(let detail): "Import failed: \(detail)."
        }
    }
}
