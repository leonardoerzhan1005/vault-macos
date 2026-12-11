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
    /// Sites that can be checked from this Mac, by site id.
    private(set) var targets: [String: SiteTarget] = [:]

    @ObservationIgnored private var pending: AuditRace?
    @ObservationIgnored private var cancelled = false
    /// The server part may never hang the view: give up after this long.
    static let deadline: Duration = .seconds(90)

    func cancel() {
        cancelled = true
        pending?.finish(.failure(AuditStopped(reason: "Stopped.")))
    }

    /// Runs `execute` but returns (with an error) at the deadline or on Stop, even if the
    /// server never answers.
    private func withDeadline(_ execute: @escaping @Sendable () async throws -> String) async throws -> String {
        let race = AuditRace()
        pending = race
        defer { pending = nil }
        return try await withCheckedThrowingContinuation { continuation in
            race.begin(continuation)
            let work = Task {
                do { race.finish(.success(try await execute())) } catch { race.finish(.failure(error)) }
            }
            let timer = Task {
                try? await Task.sleep(for: Self.deadline)
                if Task.isCancelled { return }
                race.finish(.failure(AuditStopped(reason: "The server didn’t answer within 90 seconds.")))
            }
            // Whoever wins, stop the others: no audit keeps running after Stop, and no
            // 90-second timer outlives a finished audit.
            race.onFinish {
                work.cancel()
                timer.cancel()
            }
        }
    }

    var isRunning: Bool { if case .running = phase { true } else { false } }

    var counts: [AuditStatus: Int] {
        Dictionary(grouping: sites + containers + boot, by: \.status).mapValues(\.count)
    }

    /// `execute` runs `AuditScript.command` on the server and returns its output.
    /// `sshHost` (as typed in the connection) also counts as this server's address when
    /// checking where domains point.
    func run(sshHost: String? = nil, _ execute: @escaping @Sendable () async throws -> String) async {
        guard !isRunning else { return }
        phase = .running("Reading the server…")
        cancelled = false
        checks = [:]
        do {
            let output = try await withDeadline(execute)
            var report = AuditReport(output: output)
            if let sshHost, !sshHost.isEmpty {
                report.addresses.formUnion(await SiteProbe.resolve(sshHost))
            }
            self.report = report
            rebuild()
            phase = .running("Checking sites from this Mac…")
            let probes: [(id: String, host: String, port: Int, tls: Bool)] = Self.probes(for: report)
            targets = Dictionary(probes.map { ($0.id, SiteTarget(host: $0.host, port: $0.port, tls: $0.tls)) },
                                 uniquingKeysWith: { first, _ in first })
            // At most 8 connections from the Mac at a time.
            await withTaskGroup(of: (String, SiteCheck).self) { group in
                var next = probes.makeIterator()
                func addNext() {
                    guard let probe = next.next() else { return }
                    group.addTask { (probe.id, await SiteProbe.check(host: probe.host, port: probe.port, tls: probe.tls)) }
                }
                for _ in 0..<8 { addNext() }
                for await (id, check) in group {
                    if cancelled { group.cancelAll(); break }
                    checks[id] = check
                    rebuild()
                    addNext()
                }
            }
            finishedAt = Date()
            phase = .done
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Sites with a real domain, and the port and scheme to try them on.
    static func probes(for report: AuditReport) -> [(id: String, host: String, port: Int, tls: Bool)] {
        report.sites.compactMap { site in
            guard let host = site.primaryName, host.contains("."), !host.hasPrefix("*"), !host.hasPrefix("~") else { return nil }
            let tls = site.ssl
            let port = tls ? (site.ports.contains(443) ? 443 : site.ports.first { $0 != 80 && $0 != 8080 } ?? 443)
                           : (site.ports.contains(80) ? 80 : site.ports.first ?? 80)
            return (site.id, host, port, tls)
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

struct SiteTarget: Hashable, Sendable {
    let host: String
    let port: Int
    let tls: Bool
}

struct AuditStopped: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// First result wins: the command's output, the deadline, or Stop.
private final class AuditRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String, Error>?
    private var finished = false
    private var early: Result<String, Error>?
    private var cleanup: (@Sendable () -> Void)?
    private var cleanedUp = false

    func onFinish(_ action: @escaping @Sendable () -> Void) {
        let runNow: Bool = lock.withLock {
            if finished { return true }
            cleanup = action
            return false
        }
        if runNow { action() }
    }

    func begin(_ continuation: CheckedContinuation<String, Error>) {
        let result: Result<String, Error>? = lock.withLock {
            if let early { return early }
            self.continuation = continuation
            return nil
        }
        if let result { continuation.resume(with: result) }
    }

    func finish(_ result: Result<String, Error>) {
        let (target, action): (CheckedContinuation<String, Error>?, (@Sendable () -> Void)?) = lock.withLock {
            guard !finished else { return (nil, nil) }
            finished = true
            let action = cleanup
            cleanup = nil
            if let continuation {
                self.continuation = nil
                return (continuation, action)
            }
            early = result
            return (nil, action)
        }
        target?.resume(with: result)
        action?()
    }
}
