import Darwin
import Foundation
import Observation
import SwiftData
import VaultAgent
import VaultModels
import VaultSecurity
import VaultStore

/// Runs Vault's ssh-agent when enabled in Settings. Keys stay in the Keychain or the
/// Secure Enclave; every signature asks for Touch ID; nothing is offered while locked.
@MainActor
@Observable
final class AgentService {
    static let enabledKey = "sshAgentEnabled"

    private(set) var isRunning = false
    private(set) var errorMessage: String?
    @ObservationIgnored private var server: SSHAgentServer?
    @ObservationIgnored private let provider: VaultAgentKeys

    /// Inside the app container (the sandbox's home), short enough for sockaddr_un.
    let socketPath = NSHomeDirectory() + "/agent.sock"

    init(keys: KeyStore, container: ModelContainer, lock: LockController) {
        provider = VaultAgentKeys(keys: keys, container: container, lock: lock)
    }

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            newValue ? start() : stop()
        }
    }

    /// `~/Library/Containers/.../agent.sock`, as it goes into ~/.ssh/config.
    var displayPath: String {
        guard let home = getpwuid(getuid()).flatMap({ String(validatingCString: $0.pointee.pw_dir) }),
              socketPath.hasPrefix(home + "/") else { return socketPath }
        return "~" + socketPath.dropFirst(home.count)
    }

    var configSnippet: String {
        "Host *\n    IdentityAgent \"\(displayPath)\""
    }

    func startIfEnabled() {
        if UserDefaults.standard.bool(forKey: Self.enabledKey) { start() }
    }

    func start() {
        guard server == nil else { return }
        let server = SSHAgentServer(socketPath: socketPath, provider: provider)
        do {
            try server.start()
            self.server = server
            isRunning = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            isRunning = false
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isRunning = false
    }
}

/// Keys the agent offers: every key in the vault, named as in the Keys window.
struct VaultAgentKeys: AgentKeyProvider {
    let keys: KeyStore
    let container: ModelContainer
    let lock: LockController

    func identities() async -> [SSHPublicKey] {
        await MainActor.run { records().map(\.key) }
    }

    func sign(keyBlob: Data, data: Data, flags: UInt32) async throws -> Data {
        let match = await MainActor.run { records().first { $0.key.blob == keyBlob } }
        guard let match else { throw VaultError.keyMalformed }
        let material = try await keys.materialRequiringPresence(
            for: match.id, reason: "sign in over SSH with your key “\(match.key.comment)”")
        return try SSHSigner.sign(data, with: material, flags: flags)
    }

    @MainActor
    private func records() -> [(id: UUID, key: SSHPublicKey)] {
        guard !lock.isLocked else { return [] }
        let descriptor = FetchDescriptor<SSHKeyRecord>(sortBy: [SortDescriptor(\.createdAt)])
        let all = (try? container.mainContext.fetch(descriptor)) ?? []
        return all.compactMap { record in
            SSHPublicKey(openSSHLine: record.publicKey).map {
                (id: record.id, key: SSHPublicKey(blob: $0.blob, comment: record.name))
            }
        }
    }
}
