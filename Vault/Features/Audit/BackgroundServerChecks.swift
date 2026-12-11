import CryptoKit
import Foundation
import SwiftUI
import VaultAudit
import VaultModels
import VaultSecurity
@_spi(Audit) import VaultSFTP

/// The one SSH key Vault uses for background checks. Its seed lives in the Keychain
/// (readable after the first login, so checks run while the screen is locked); servers
/// only let it run ~/.vault/monitor.sh.
enum MonitorKey {
    static let owner = UUID(uuidString: "6D6F6E69-746F-7200-0000-7661756C7421")!
    private static var secret: SecretKey { SecretKey(owner: owner, kind: .monitorKey) }

    /// Loads the key, creating it the first time.
    static func material(keychain: any KeychainService, create: Bool) throws -> SSHPrivateKeyMaterial? {
        if let seed = try keychain.read(secret, context: nil) { return .ed25519(seed: seed) }
        guard create else { return nil }
        let seed = Curve25519.Signing.PrivateKey().rawRepresentation
        try keychain.store(seed, for: secret, protection: .afterFirstUnlock)
        return .ed25519(seed: seed)
    }

    /// "ssh-ed25519 AAAA…"
    static func publicKeyLine(_ material: SSHPrivateKeyMaterial) throws -> String {
        guard case .ed25519(let seed) = material else { throw VaultError.notConnected }
        let publicKey = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        var blob = Data()
        func string(_ bytes: Data) {
            withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { blob.append(contentsOf: $0) }
            blob.append(bytes)
        }
        string(Data("ssh-ed25519".utf8))
        string(publicKey)
        return "ssh-ed25519 \(blob.base64EncodedString())"
    }
}

/// A server checked every hour with the monitoring key. No secrets: address and results.
struct MonitoredServer: Codable, Hashable, Identifiable {
    var connectionID: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var enabledAt = Date()
    var lastCheck: Date?
    var lastError: String?
    var consecutiveFailures = 0
    var alertedUnreachable = false
    /// Current problems, keyed (see MonitorScript.problems).
    var problems: [String: String] = [:]
    var id: UUID { connectionID }

    var status: AuditStatus {
        if consecutiveFailures >= 2 { return .problem }
        if lastCheck == nil { return .unknown }
        return problems.isEmpty ? (consecutiveFailures > 0 ? .warning : .ok) : .problem
    }
}

extension SiteMonitorService {
    // MARK: Enabling (over a normal, Touch ID session)

    /// Installs the check script and the monitoring key on the server of `session`.
    func enableBackgroundChecks(session: SSHSession, target: SessionTarget) async throws {
        guard let keychain else { throw VaultError.notConnected }
        guard let material = try MonitorKey.material(keychain: keychain, create: true) else { return }
        let publicKey = try MonitorKey.publicKeyLine(material)
        let output = try await session.execute(MonitorScript.installCommand(publicKey: publicKey))
        guard output.contains("VAULT-MONITOR-INSTALLED") else {
            throw MonitorSetupError(message: output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300).description)
        }
        servers[target.connectionID] = MonitoredServer(connectionID: target.connectionID, name: target.name,
                                                       host: target.endpoint.host, port: target.endpoint.port,
                                                       username: target.endpoint.username)
        save()
        Task { await checkServer(target.connectionID) }
    }

    func disableBackgroundChecks(session: SSHSession?, connectionID: UUID) async throws {
        if let session, let keychain, let material = try MonitorKey.material(keychain: keychain, create: false),
           let command = MonitorScript.uninstallCommand(publicKey: try MonitorKey.publicKeyLine(material)) {
            let output = try await session.execute(command)
            guard output.contains("VAULT-MONITOR-REMOVED") else {
                throw MonitorSetupError(message: output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300).description)
            }
        }
        servers[connectionID] = nil
        loads[connectionID] = nil
        save()
    }

    // MARK: Checking

    func checkServers() async {
        for id in servers.keys.sorted(by: { $0.uuidString < $1.uuidString }) { await checkServer(id) }
    }

    func checkServer(_ id: UUID) async {
        guard servers[id] != nil, let keychain, let knownHosts, !serversInFlight.claim([id]).isEmpty else { return }
        defer { serversInFlight.release([id]) }
        guard var server = servers[id] else { return }
        let endpoint = SSHEndpoint(host: server.host, port: server.port, username: server.username)
        var alerts: [MonitorAlert] = []
        do {
            guard let material = try MonitorKey.material(keychain: keychain, create: false) else {
                throw MonitorSetupError(message: "The monitoring key is missing from the Keychain. Turn background checks off and on again.")
            }
            // Never approve a host key in the background: an unknown or changed key fails.
            let session = SSHSession(endpoint: endpoint, knownHosts: knownHosts,
                                     credential: { .privateKey(material) }, approveHostKey: { _ in false })
            let output: String
            do {
                output = try await Self.withTimeout(seconds: 90) {
                    try await session.connect()
                    return try await session.execute("check")
                }
                await session.close()
            } catch {
                await session.close()
                throw error
            }
            let (report, stats) = MonitorScript.parse(output)
            let problems = MonitorScript.problems(in: report)
            for (key, text) in problems where server.problems[key] == nil {
                alerts.append(MonitorAlert(kind: .down, severity: .danger, siteID: "server|\(id)|\(key)",
                                           title: "Problem on \(server.name)", body: text))
            }
            for (key, text) in server.problems where problems[key] == nil {
                alerts.append(MonitorAlert(kind: .recovered, siteID: "server|\(id)|\(key)",
                                           title: "Fixed on \(server.name)", body: text))
            }
            if server.alertedUnreachable {
                alerts.append(MonitorAlert(kind: .recovered, siteID: "server|\(id)|ssh",
                                           title: "\(server.name) answers again", body: "Background checks work again."))
            }
            // Turned off while the check ran: drop the result.
            guard servers[id] != nil else { return }
            server.problems = problems
            server.lastError = nil
            server.consecutiveFailures = 0
            server.alertedUnreachable = false
            server.lastCheck = Date()
            servers[id] = server
            if let stats { record(stats, connectionID: id, server: server.name) }
        } catch {
            server.lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            server.consecutiveFailures += 1
            server.lastCheck = Date()
            if server.consecutiveFailures >= 2 && !server.alertedUnreachable {
                server.alertedUnreachable = true
                alerts.append(MonitorAlert(kind: .down, severity: .danger, siteID: "server|\(id)|ssh",
                                           title: "Can’t check \(server.name)",
                                           body: "The background check failed twice: \(server.lastError ?? "no answer"). The server may be down, or its host key changed."))
            }
            servers[id] = server
        }
        save()
        for alert in alerts { await post(alert) }
    }

    private static func withTimeout<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw MonitorSetupError(message: "No answer within \(Int(seconds)) seconds.")
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }
}

struct MonitorSetupError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// "Background checks" switch for one server, shown in the Audit and Load views.
struct BackgroundChecksButton: View {
    let model: SessionModel
    @Environment(AppEnvironment.self) private var env
    @State private var isConfirming = false
    @State private var isWorking = false

    private var isOn: Bool { env.monitor.servers[model.target.connectionID] != nil }

    var body: some View {
        Button {
            isConfirming = true
        } label: {
            if isWorking {
                ProgressView().controlSize(.mini)
            } else {
                Label(isOn ? "Hourly checks on" : "Check hourly…", systemImage: isOn ? "clock.badge.checkmark" : "clock.arrow.circlepath")
            }
        }
        .buttonStyle(ClassicBarButtonStyle())
        .disabled(isWorking || model.state != .connected)
        .help(isOn ? "Vault checks this server every hour with its monitoring key. Click to turn off."
                   : "Let Vault check this server every hour (containers, sites, disk, load), also when it’s locked.")
        .confirmationDialog(isOn ? "Stop hourly checks of “\(model.target.name)”?" : "Check “\(model.target.name)” every hour?",
                            isPresented: $isConfirming, titleVisibility: .visible) {
            if isOn {
                Button("Turn Off and Remove the Key", role: .destructive) { run(enable: false) }
            } else {
                Button(model.target.isProduction ? "Install on PRODUCTION Server" : "Install and Turn On") { run(enable: true) }
            }
        } message: {
            Text(isOn
                 ? "Vault removes its monitoring key from ~/.ssh/authorized_keys and deletes ~/.vault/monitor.sh."
                 : "Vault writes a read-only check script to ~/.vault/monitor.sh and adds one line to ~/.ssh/authorized_keys for its own monitoring key. That key can only run this script: no shell, no file changes, no port forwarding. Your password and keys stay behind Touch ID. Note: the script reads the web server configs, so whoever had this key could read them too.")
        }
    }

    private func run(enable: Bool) {
        guard let session = model.sessionForTools else { return }
        isWorking = true
        let monitor = env.monitor
        let target = model.target
        Task {
            do {
                if enable {
                    try await monitor.enableBackgroundChecks(session: session, target: target)
                } else {
                    try await monitor.disableBackgroundChecks(session: session, connectionID: target.connectionID)
                }
            } catch {
                env.present(error, title: enable ? "Couldn’t turn on hourly checks" : "Couldn’t turn off hourly checks")
            }
            isWorking = false
        }
    }
}
