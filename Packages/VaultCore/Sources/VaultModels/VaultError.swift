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
    // Network / SSH
    case hostUnreachable(String)
    case connectionRefused(String)
    case connectionTimedOut(String)
    case connectionLost
    case notConnected
    case authenticationRejected
    case hostKeyRejected
    case hostKeyChanged(String)
    // Remote file system
    case noSuchFile(String)
    case permissionDenied(String)
    case alreadyExists(String)
    case remote(String)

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
        case .hostUnreachable(let host): "Cannot reach \(host). Check the address and your network connection."
        case .connectionRefused(let host): "\(host) refused the connection. Is SSH running on that port?"
        case .connectionTimedOut(let host): "\(host) did not answer in time."
        case .connectionLost: "The connection was lost. Reconnecting…"
        case .notConnected: "Not connected to the server."
        case .authenticationRejected: "The server rejected the username, password or key."
        case .hostKeyRejected: "The server's identity was not confirmed, so Vault did not connect."
        case .hostKeyChanged(let host):
            "The identity of \(host) has CHANGED. This can mean someone is intercepting the connection. Vault did not connect."
        case .noSuchFile(let path): "“\(path)” does not exist."
        case .permissionDenied(let path): "Permission denied: “\(path)”."
        case .alreadyExists(let path): "“\(path)” already exists."
        case .remote(let message): "Server error: \(message)"
        }
    }
}
