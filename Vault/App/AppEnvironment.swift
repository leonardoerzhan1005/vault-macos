import Foundation
import Observation
import SwiftData
import VaultCache
import VaultModels
import VaultSecurity
import VaultStore
import VaultTransfers

/// Sheets that can be opened from menus, toolbar and the sidebar.
enum AppSheet: Identifiable, Hashable {
    case newConnection
    case editConnection(UUID)
    case keys
    case importSSHConfig
    case exportBackup
    case importBackup

    var id: String {
        switch self {
        case .newConnection: "new"
        case .editConnection(let id): "edit-\(id)"
        case .keys: "keys"
        case .importSSHConfig: "ssh-config"
        case .exportBackup: "export"
        case .importBackup: "import"
        }
    }
}

struct PresentedError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// Dependency container. Services are protocols/actors from VaultCore; tests and
/// previews swap in in-memory implementations.
@MainActor
@Observable
final class AppEnvironment {
    let modelContainer: ModelContainer
    let gate: BiometricGate
    let keychain: any KeychainService
    let secrets: SecretStore
    let keys: KeyStore
    let lock: LockController
    let clipboard = ClipboardGuard()
    let knownHosts: KnownHostsStore
    let directoryCache: DirectoryCache
    let transfers: TransferCenter
    let agent: AgentService
    let monitor: SiteMonitorService

    var activeSheet: AppSheet?
    var presentedError: PresentedError?

    init(
        modelContainer: ModelContainer, keychain: any KeychainService, gate: BiometricGate,
        knownHosts: KnownHostsStore = KnownHostsStore(fileURL: KnownHostsStore.defaultURL()),
        directoryCache: DirectoryCache = DirectoryCache()
    ) {
        self.modelContainer = modelContainer
        self.knownHosts = knownHosts
        self.directoryCache = directoryCache
        let stored = UserDefaults.standard.integer(forKey: TransferSettings.maxConcurrentKey)
        self.transfers = TransferCenter(manager: TransferManager(maxConcurrent: stored > 0 ? stored : 3))
        self.keychain = keychain
        self.gate = gate
        self.secrets = SecretStore(keychain: keychain, gate: gate)
        let keys = KeyStore(keychain: keychain, gate: gate)
        let lock = LockController(gate: gate)
        self.keys = keys
        self.lock = lock
        self.agent = AgentService(keys: keys, container: modelContainer, lock: lock)
        self.monitor = SiteMonitorService(keychain: keychain, knownHosts: knownHosts)
    }

    static func live() -> AppEnvironment {
        let container: ModelContainer
        do {
            container = try VaultDatabase.makeContainer()
        } catch {
            Log.store.fault("Cannot open the store: \(error.localizedDescription, privacy: .public)")
            // Keep the app usable; nothing is persisted in this mode.
            container = try! VaultDatabase.makeContainer(inMemory: true)
        }
        let env = AppEnvironment(modelContainer: container, keychain: SystemKeychain(), gate: BiometricGate())
        env.lock.startMonitoring()
        PreviewCache.prune()
        env.agent.startIfEnabled()
        env.monitor.start()
        LoginItem.enableOnFirstLaunch()
        return env
    }

    static func preview() -> AppEnvironment {
        AppEnvironment(
            modelContainer: try! VaultDatabase.makeContainer(inMemory: true),
            keychain: InMemoryKeychain(), gate: BiometricGate())
    }

    func present(_ error: Error, title: String = "Something went wrong") {
        if let vaultError = error as? VaultError, vaultError == .authenticationCancelled { return }
        presentedError = PresentedError(title: title, message: error.localizedDescription)
    }
}
