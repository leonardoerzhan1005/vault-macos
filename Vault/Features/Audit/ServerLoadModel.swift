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
                let result: Result<ServerStats, Error>
                do { result = .success(ServerStats(output: try await execute())) } catch { result = .failure(error) }
                // A stopped poll must not overwrite the view after stop().
                if Task.isCancelled { return }
                // Only touch self briefly: the model isn't kept alive while sleeping.
                guard self?.handle(result, report: report) == true else { return }
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }

    private func handle(_ result: Result<ServerStats, Error>, report: @MainActor (ServerStats) -> Void) -> Bool {
        switch result {
        case .success(let stats):
            apply(stats)
            report(stats)
        case .failure(let error):
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        return true
    }

    private func apply(_ stats: ServerStats) {
        self.stats = stats
        error = nil
        if let cpu = stats.cpu { cpuHistory = Array((cpuHistory + [cpu]).suffix(Self.historyLength)) }
        memoryHistory = Array((memoryHistory + [stats.memoryUsedFraction]).suffix(Self.historyLength))
    }
}
