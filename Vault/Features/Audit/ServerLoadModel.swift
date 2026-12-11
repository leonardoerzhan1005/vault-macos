import Foundation
import Observation
import VaultAudit

/// Live load of one server while its "Load" view is open: refreshed every few seconds
/// over the window's existing SSH connection, with a short history for the graphs.
@MainActor
@Observable
final class ServerLoadModel {
    private(set) var stats: ServerStats?
    private(set) var cpuHistory: [Double] = []
    private(set) var memoryHistory: [Double] = []
    private(set) var error: String?
    private(set) var isRunning = false

    static let interval: Duration = .seconds(5)
    static let historyLength = 60   // 5 minutes

    @ObservationIgnored private var task: Task<Void, Never>?

    /// `execute` runs `ServerStats.command`; `report` gets each new sample.
    func start(_ execute: @escaping @Sendable () async throws -> String, report: @escaping @MainActor (ServerStats) -> Void) {
        guard task == nil else { return }
        isRunning = true
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let output = try await execute()
                    let stats = ServerStats(output: output)
                    guard let self else { return }
                    self.apply(stats)
                    report(stats)
                } catch {
                    guard let self else { return }
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    private func apply(_ stats: ServerStats) {
        self.stats = stats
        error = nil
        if let cpu = stats.cpu { cpuHistory = Array((cpuHistory + [cpu]).suffix(Self.historyLength)) }
        memoryHistory = Array((memoryHistory + [stats.memoryUsedFraction]).suffix(Self.historyLength))
    }
}
