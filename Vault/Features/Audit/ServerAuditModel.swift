import Foundation
import Observation
import VaultAudit

/// State of the "Audit" view of one session window.
@MainActor
@Observable
final class ServerAuditModel {
    enum Phase: Equatable {
        case idle
        case running(String)
        case done
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var report: AuditReport?
    private(set) var checks: [String: SiteCheck] = [:]
    private(set) var sites: [AuditItem] = []
    private(set) var containers: [AuditItem] = []
    private(set) var ports: [AuditItem] = []
    private(set) var boot: [AuditItem] = []
    private(set) var finishedAt: Date?

    var isRunning: Bool { if case .running = phase { true } else { false } }

    var counts: [AuditStatus: Int] {
        Dictionary(grouping: sites + containers + boot, by: \.status).mapValues(\.count)
    }

    /// `execute` runs `AuditScript.command` on the server and returns its output.
    func run(_ execute: @escaping @Sendable () async throws -> String) async {
        guard !isRunning else { return }
        phase = .running("Reading the server…")
        checks = [:]
        do {
            let output = try await execute()
            let report = AuditReport(output: output)
            self.report = report
            rebuild()
            phase = .running("Checking sites from this Mac…")
            await withTaskGroup(of: (String, SiteCheck).self) { group in
                for site in report.sites {
                    guard let host = site.primaryName, host.contains("."), !host.hasPrefix("*"), !host.hasPrefix("~") else { continue }
                    let tls = site.ssl
                    let port = tls ? (site.ports.contains(443) ? 443 : site.ports.first ?? 443)
                                   : (site.ports.contains(80) ? 80 : site.ports.first ?? 80)
                    let id = site.id
                    group.addTask { (id, await SiteProbe.check(host: host, port: port, tls: tls)) }
                }
                for await (id, check) in group {
                    checks[id] = check
                    rebuild()
                }
            }
            finishedAt = Date()
            phase = .done
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func rebuild() {
        guard let report else { return }
        sites = report.sites.map { AuditAnalyzer.site($0, in: report, check: checks[$0.id]) }
            .sorted { $0.status != $1.status ? $0.status > $1.status : $0.title < $1.title }
        containers = report.containers.map { AuditAnalyzer.container($0, in: report) }
        ports = report.listeners.map { AuditAnalyzer.listener($0, in: report) }
        boot = AuditAnalyzer.bootChecks(report)
    }
}
