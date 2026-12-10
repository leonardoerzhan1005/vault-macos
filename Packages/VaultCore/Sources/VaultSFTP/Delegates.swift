import Foundation
import NIOCore
@preconcurrency import NIOSSH
import VaultModels
import VaultSecurity

/// Offers credentials one after another (a password, one key, or several keys) until the
/// server accepts one or they run out.
final class CredentialAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let offers: [NIOSSHUserAuthenticationOffer.Offer]
    private let needs: NIOSSHAvailableUserAuthenticationMethods
    private let lock = NSLock()
    private var next = 0

    init(username: String, password: String) {
        self.username = username
        self.offers = [.password(.init(password: password))]
        self.needs = .password
    }

    convenience init(username: String, key: NIOSSHPrivateKey) {
        self.init(username: username, keys: [key])
    }

    init(username: String, keys: [NIOSSHPrivateKey]) {
        self.username = username
        self.offers = keys.map { .privateKey(.init(privateKey: $0)) }
        self.needs = .publicKey
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let index = lock.withLock { () -> Int in
            defer { next += 1 }
            return next
        }
        guard index < offers.count, availableMethods.contains(needs) else {
            nextChallengePromise.succeed(nil)
            return
        }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: offers[index]))
    }
}

/// Checks the server key against Vault's known_hosts and asks the user when needed.
final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    enum Outcome: Sendable { case trusted, rejected, changedRejected }

    private let host: String
    private let port: Int
    private let knownHosts: KnownHostsStore
    private let approve: HostKeyApprover
    private let lock = NSLock()
    private var _outcome: Outcome?

    var outcome: Outcome? { lock.withLock { _outcome } }

    init(host: String, port: Int, knownHosts: KnownHostsStore, approve: @escaping HostKeyApprover) {
        self.host = host
        self.port = port
        self.knownHosts = knownHosts
        self.approve = approve
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard let key = SSHPublicKey(openSSHLine: String(openSSHPublicKey: hostKey)) else {
            record(.rejected)
            validationCompletePromise.fail(VaultError.hostKeyRejected)
            return
        }
        let host = host, port = port, knownHosts = knownHosts, approve = approve
        Task {
            do {
                let verdict = try await knownHosts.verdict(host: host, port: port, key: key)
                if verdict == .trusted {
                    self.record(.trusted)
                    validationCompletePromise.succeed(())
                    return
                }
                let challenge = HostKeyChallenge(host: host, port: port, key: key, verdict: verdict)
                if case .changed = verdict {
                    // Hard stop: never continue with a changed key, whatever the UI answers.
                    // The user removes the old key in Settings → Known Hosts to accept a new one.
                    _ = await approve(challenge)
                    self.record(.changedRejected)
                    validationCompletePromise.fail(VaultError.hostKeyRejected)
                    return
                }
                guard await approve(challenge) else {
                    self.record(.rejected)
                    validationCompletePromise.fail(VaultError.hostKeyRejected)
                    return
                }
                try await knownHosts.trust(host: host, port: port, key: key)
                self.record(.trusted)
                validationCompletePromise.succeed(())
            } catch {
                self.record(.rejected)
                validationCompletePromise.fail(error)
            }
        }
    }

    private func record(_ outcome: Outcome) {
        lock.withLock { _outcome = outcome }
    }
}
