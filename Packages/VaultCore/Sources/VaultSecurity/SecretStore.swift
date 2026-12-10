import Foundation
import VaultModels

/// High-level access to connection secrets. Runs off the main thread (actor),
/// because a Keychain read may block while the system shows the Touch ID prompt.
public actor SecretStore {
    private let keychain: any KeychainService
    private let gate: BiometricGate

    public init(keychain: any KeychainService, gate: BiometricGate) {
        self.keychain = keychain
        self.gate = gate
    }

    public func setPassword(_ password: String, for connection: UUID) throws {
        try keychain.store(Data(password.utf8), for: SecretKey(owner: connection, kind: .password), protection: .userPresence)
    }

    public func removePassword(for connection: UUID) throws {
        try keychain.remove(SecretKey(owner: connection, kind: .password))
    }

    /// Reads the password, prompting for Touch ID if the 5-minute window has expired.
    public func password(for connection: UUID, reason: String = "access the server password") async throws -> String? {
        let context = try await gate.authenticate(reason: reason)
        guard let data = try keychain.read(SecretKey(owner: connection, kind: .password), context: context) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    public func removeAll(for owner: UUID) throws {
        try keychain.removeAll(owner: owner)
    }
}
