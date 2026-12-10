import Foundation
import LocalAuthentication
import VaultModels

/// Owns the LAContext that unlocks the vault. One Touch ID / password prompt
/// is reused for Keychain reads for `reuseDuration` seconds (default 5 minutes).
public final class BiometricGate: @unchecked Sendable {
    private let lock = NSLock()
    private var context: LAContext?
    private var authenticatedAt: Date?
    public let reuseDuration: TimeInterval

    public init(reuseDuration: TimeInterval = 300) {
        self.reuseDuration = min(reuseDuration, LATouchIDAuthenticationMaximumAllowableReuseDuration)
    }

    public var canAuthenticate: Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// Context authenticated within the reuse window, or nil.
    public var currentContext: AuthContext? {
        lock.withLock {
            guard let context, let authenticatedAt,
                  Date().timeIntervalSince(authenticatedAt) < reuseDuration else { return nil }
            return AuthContext(context)
        }
    }

    /// Returns a fresh context, prompting for Touch ID / password if the last one expired.
    public func authenticate(reason: String) async throws -> AuthContext {
        if let current = currentContext { return current }
        let newContext = LAContext()
        newContext.touchIDAuthenticationAllowableReuseDuration = reuseDuration
        newContext.localizedCancelTitle = "Cancel"
        let wrapped = AuthContext(newContext)
        try await Self.evaluate(wrapped, reason: reason)
        lock.withLock {
            context?.invalidate()
            context = newContext
            authenticatedAt = Date()
        }
        return wrapped
    }

    /// Always prompts, and does not extend the reuse window. Used for ssh-agent signatures,
    /// where any local program could otherwise ride on an earlier unlock.
    public func authenticateFresh(reason: String) async throws -> AuthContext {
        let newContext = LAContext()
        newContext.localizedCancelTitle = "Deny"
        let wrapped = AuthContext(newContext)
        try await Self.evaluate(wrapped, reason: reason)
        return wrapped
    }

    /// Forget the authenticated context (auto-lock, sleep, screen lock).
    public func invalidate() {
        lock.withLock {
            context?.invalidate()
            context = nil
            authenticatedAt = nil
        }
    }

    private static func evaluate(_ context: AuthContext, reason: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            context.laContext.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: map(error))
                }
            }
        }
    }

    private static func map(_ error: Error?) -> VaultError {
        guard let laError = error as? LAError else { return .authenticationFailed }
        switch laError.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback: return .authenticationCancelled
        case .biometryNotAvailable, .passcodeNotSet, .biometryNotEnrolled: return .biometryUnavailable
        default: return .authenticationFailed
        }
    }
}
