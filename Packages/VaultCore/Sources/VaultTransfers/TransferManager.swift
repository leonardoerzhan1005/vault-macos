import Foundation
import VaultModels

/// Queue of file transfers between any two `RemoteFileSystem`s (Mac ⇄ server, server ⇄ server).
///
/// - Up to `maxConcurrent` jobs run at once (3 by default); a job is one dropped item,
///   files inside a folder go one after another.
/// - Files are written to "name.vaultpart" and renamed when complete, so a destination
///   is never half-written. A dropped connection resumes from the partial file's size.
/// - Progress is read by a ticker (4×/s) from lock-protected counters: no task per chunk.
public actor TransferManager {
    public nonisolated let updates: AsyncStream<[TransferSnapshot]>
    private let continuation: AsyncStream<[TransferSnapshot]>.Continuation

    public private(set) var maxConcurrent: Int
    private let maxRetries: Int
    private let retryBaseDelay: Duration
    private let tickInterval: Duration

    private var order: [UUID] = []
    private var jobs: [UUID: Job] = [:]
    private var batches: [UUID: Batch] = [:]
    private var ticker: Task<Void, Never>?
    private var waiters: [UUID: [CheckedContinuation<TransferStatus, Never>]] = [:]

    public init(
        maxConcurrent: Int = 3, maxRetries: Int = 5,
        retryBaseDelay: Duration = .seconds(1), tickInterval: Duration = .milliseconds(250)
    ) {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [TransferSnapshot].self, bufferingPolicy: .bufferingNewest(1))
        self.updates = stream
        self.continuation = continuation
        self.maxConcurrent = max(1, maxConcurrent)
        self.maxRetries = maxRetries
        self.retryBaseDelay = retryBaseDelay
        self.tickInterval = tickInterval
    }

    deinit { continuation.finish() }

    // MARK: Public API

    /// Adds transfers to the queue. Conflicts in this batch are answered by `resolver`
    /// (once per conflict, or once for all if the answer says so).
    @discardableResult
    public func enqueue(
        _ requests: [TransferRequest], from source: TransferEndpoint, to destination: TransferEndpoint,
        owner: UUID, options: TransferOptions = TransferOptions(),
        resolver: @escaping ConflictResolver
    ) -> [UUID] {
        guard !requests.isEmpty else { return [] }
        let batch = UUID()
        batches[batch] = Batch(resolver: resolver)
        var ids: [UUID] = []
        for request in requests {
            let id = UUID()
            let snapshot = TransferSnapshot(
                id: id, owner: owner, name: request.item.name, isFolder: request.item.isDirectoryLike,
                direction: TransferDirection(source: source, destination: destination),
                sourceLabel: source.label, destinationLabel: destination.label,
                destination: request.destination.parent, createdAt: Date())
            jobs[id] = Job(
                id: id, batch: batch, request: request, source: source, destination: destination,
                options: options, snapshot: snapshot)
            order.append(id)
            ids.append(id)
        }
        publish()
        schedule()
        return ids
    }

    public func snapshots() -> [TransferSnapshot] {
        order.compactMap { jobs[$0]?.snapshot }
    }

    public func setMaxConcurrent(_ value: Int) {
        maxConcurrent = max(1, value)
        schedule()
    }

    public func pause(_ id: UUID) {
        guard let job = jobs[id] else { return }
        if job.task != nil {
            job.stopReason = .pause
            job.task?.cancel()
        } else if job.snapshot.status == .queued {
            job.snapshot.status = .paused
            publish()
        }
    }

    /// Resumes a paused job or retries a failed one, continuing where it stopped.
    public func resume(_ id: UUID) {
        guard let job = jobs[id], job.task == nil else { return }
        switch job.snapshot.status {
        case .paused, .failed:
            job.snapshot.status = .queued
            job.snapshot.finishedAt = nil
            publish()
            schedule()
        default:
            break
        }
    }

    public func cancel(_ id: UUID) {
        guard let job = jobs[id] else { return }
        if job.task != nil {
            job.stopReason = .cancel
            job.task?.cancel()
            return
        }
        switch job.snapshot.status {
        case .queued, .paused, .failed:
            job.snapshot.status = .cancelled
            job.snapshot.finishedAt = Date()
            removePartial(job)
            finish(job)
            publish()
        default:
            break
        }
    }

    public func cancelAll(owner: UUID) {
        for id in order where jobs[id]?.snapshot.owner == owner && jobs[id]?.snapshot.status.isFinished == false {
            cancel(id)
        }
    }

    /// Removes a finished transfer from the list.
    public func remove(_ id: UUID) {
        guard let job = jobs[id], job.snapshot.status.isFinished else { return }
        removePartial(job)
        jobs[id] = nil
        order.removeAll { $0 == id }
        dropUnusedBatches()
        publish()
    }

    public func clearFinished(owner: UUID? = nil) {
        let finished = order.filter { id in
            guard let snapshot = jobs[id]?.snapshot else { return false }
            return snapshot.status.isFinished && (owner == nil || snapshot.owner == owner)
        }
        for id in finished {
            if let job = jobs[id] { removePartial(job) }
            jobs[id] = nil
        }
        order.removeAll { finished.contains($0) }
        dropUnusedBatches()
        publish()
    }

    /// Waits until the job completes, fails or is cancelled (not while it is paused).
    public func waitUntilFinished(_ id: UUID) async -> TransferStatus {
        guard let job = jobs[id] else { return .cancelled }
        if job.snapshot.status.isFinished { return job.snapshot.status }
        return await withCheckedContinuation { waiters[id, default: []].append($0) }
    }

    /// For tests: waits until nothing is queued or running.
    public func waitUntilIdle() async {
        while jobs.values.contains(where: { $0.task != nil || $0.snapshot.status == .queued }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Scheduling

    private func schedule() {
        var running = jobs.values.filter { $0.task != nil }.count
        for id in order where running < maxConcurrent {
            guard let job = jobs[id], job.task == nil, job.snapshot.status == .queued else { continue }
            running += 1
            job.task = Task { await self.execute(id) }
        }
        if running > 0 { startTicker() }
    }

    private func execute(_ id: UUID) async {
        guard let job = jobs[id] else { return }
        do {
            if job.units == nil {
                job.snapshot.status = .preparing
                publish()
                let units = try await Self.plan(
                    job.request.item, at: job.request.destination, in: job.source.fileSystem, depth: 0)
                job.units = units
                job.snapshot.filesTotal = units.filter { !$0.isDirectory }.count
                job.snapshot.totalBytes = units.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.source.size) }
            }
            job.snapshot.status = .running
            job.lastSampleTime = nil
            publish()
            let units = job.units ?? []
            while job.nextUnit < units.count {
                try Task.checkCancellation()
                try await runWithRetry(job, units[job.nextUnit])
                job.nextUnit += 1
            }
            let snapshot = job.snapshot
            job.snapshot.status = snapshot.filesTotal > 0 && snapshot.filesSkipped == snapshot.filesTotal ? .skipped : .completed
            job.snapshot.transferredBytes = job.completedBytes
            job.snapshot.currentFile = nil
        } catch {
            switch job.stopReason {
            case .some(.pause):
                job.snapshot.status = .paused
            case .some(.cancel):
                job.snapshot.status = .cancelled
                removePartial(job)
            case .none:
                job.snapshot.status = .failed(Self.message(for: error))
                Log.transfers.error("Transfer failed: \(Self.message(for: error), privacy: .private)")
            }
        }
        job.snapshot.bytesPerSecond = 0
        job.task = nil
        job.stopReason = nil
        if job.snapshot.status.isFinished {
            job.snapshot.finishedAt = Date()
            finish(job)
        }
        publish()
        schedule()
    }

    private func runWithRetry(_ job: Job, _ unit: Unit) async throws {
        var attempt = 0
        while true {
            do {
                try await transfer(job, unit)
                return
            } catch {
                if job.stopReason != nil || Task.isCancelled { throw CancellationError() }
                guard Self.isRetriable(error), attempt < maxRetries else { throw error }
                attempt += 1
                job.snapshot.status = .waitingForConnection(attempt: attempt)
                job.lastSampleTime = nil
                job.snapshot.bytesPerSecond = 0
                publish()
                try await Task.sleep(for: retryBaseDelay * min(30, 1 << (attempt - 1)))
                job.snapshot.status = .running
                publish()
            }
        }
    }

    // MARK: One file or folder

    private func transfer(_ job: Job, _ unit: Unit) async throws {
        let fs = job.destination.fileSystem
        var destination = job.redirected(unit.destination)
        if job.skippedDirectories.contains(where: { destination.isInside($0) }) {
            if !unit.isDirectory { job.countSkipped(unit) }
            return
        }
        let checkConflicts = !job.options.assumeDestinationFree && !job.createdDirectories.contains(destination.parent)

        if unit.isDirectory {
            if checkConflicts, let existing = try await Self.existingItem(at: destination, in: fs) {
                if existing.isDirectoryLike { return }  // Merge into the existing folder.
                switch try await decide(job, source: unit.source, existing: existing) {
                case .skip:
                    job.skippedDirectories.append(destination)
                    return
                case .keepBoth:
                    let renamed = try await Self.freeName(for: destination, in: fs)
                    job.redirects.append((from: destination, to: renamed))
                    destination = renamed
                default:
                    try await fs.delete(destination, recursive: true)
                }
            }
            try await fs.mkdir(destination)
            job.createdDirectories.insert(destination)
            return
        }

        var replacing = false
        if checkConflicts, let existing = try await Self.existingItem(at: destination, in: fs) {
            switch try await decide(job, source: unit.source, existing: existing) {
            case .skip:
                job.countSkipped(unit)
                return
            case .keepBoth:
                destination = try await Self.freeName(for: destination, in: fs)
            default:
                replacing = true
            }
        }

        // One part file per job: two jobs to the same place never share (and corrupt) it,
        // and a part left by some earlier run is never trusted for resuming.
        let part = job.options.writeDirectly
            ? destination
            : destination.parent.appending(".\(destination.lastComponent).\(job.id.uuidString.prefix(8)).vaultpart")
        var offset: Int64 = 0
        if job.currentPart == part, let partial = try? await fs.stat(part), partial.kind == .file,
           partial.size <= unit.source.size, await Self.isUnchanged(unit.source, in: job.source.fileSystem) {
            offset = partial.size
        }
        job.currentPart = part
        job.counter.set(offset)
        job.snapshot.currentFile = unit.source.name
        try await Self.copyBytes(
            unit.source.path, from: job.source, to: part, at: job.destination, offset: offset, counter: job.counter)
        if !job.options.writeDirectly {
            if replacing { try await fs.delete(destination, recursive: true) }
            try await fs.rename(part, to: destination)
        }
        job.currentPart = nil
        if let date = unit.source.modified { try? await fs.setModificationDate(destination, to: date) }
        let written = job.counter.current
        job.snapshot.totalBytes += written - unit.source.size
        job.completedBytes += written
        job.counter.set(0)
        job.snapshot.filesDone += 1
    }

    private static func copyBytes(
        _ path: RemotePath, from source: TransferEndpoint, to part: RemotePath, at destination: TransferEndpoint,
        offset: Int64, counter: ProgressCounter
    ) async throws {
        if source.isLocal {
            try await destination.fileSystem.upload(
                URL(fileURLWithPath: path.string), to: part, offset: offset) { counter.set($0) }
        } else if destination.isLocal {
            try await source.fileSystem.download(
                path, to: URL(fileURLWithPath: part.string), offset: offset) { counter.set($0) }
        } else {
            // Server to server: relay through a temporary file (no resume across the hop).
            let temp = FileManager.default.temporaryDirectory.appending(path: "vault-relay-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await source.fileSystem.download(path, to: temp, offset: 0) { counter.set($0 / 2) }
            let half = counter.current
            try await destination.fileSystem.upload(temp, to: part, offset: 0) { counter.set(half + ($0 + 1) / 2) }
        }
    }

    // MARK: Conflicts

    private func decide(_ job: Job, source: RemoteItem, existing: RemoteItem) async throws -> ConflictAction {
        while let pending = batches[job.batch]?.asking { _ = await pending.value }
        try Task.checkCancellation()
        let action: ConflictAction
        if let all = batches[job.batch]?.applyToAll {
            action = all
        } else if let resolver = batches[job.batch]?.resolver {
            let conflict = TransferConflict(source: source, existing: existing, destinationLabel: job.destination.label)
            let asking = Task { await resolver(conflict) }
            batches[job.batch]?.asking = asking
            let answer = await asking.value
            batches[job.batch]?.asking = nil
            if answer.applyToAll { batches[job.batch]?.applyToAll = answer.action }
            try Task.checkCancellation()
            action = answer.action
        } else {
            action = .skip
        }
        return Self.resolve(action, source: source, existing: existing)
    }

    /// Turns "replace if newer" into replace or skip. Dates within a second count as equal
    /// (SFTP keeps whole seconds).
    static func resolve(_ action: ConflictAction, source: RemoteItem, existing: RemoteItem) -> ConflictAction {
        guard action == .replaceIfNewer else { return action }
        guard let new = source.modified, let old = existing.modified else { return .replace }
        return new.timeIntervalSince(old) >= 1 ? .replace : .skip
    }

    // MARK: Helpers

    private static func plan(
        _ item: RemoteItem, at destination: RemotePath, in fs: any RemoteFileSystem, depth: Int
    ) async throws -> [Unit] {
        if item.isDirectoryLike {
            // Follow a symlinked folder only when it was picked itself (avoids loops).
            if depth > 0 && item.kind == .symlink { return [] }
            var units = [Unit(source: item, destination: destination, isDirectory: true)]
            let children = try await fs.list(item.path).sorted { $0.name < $1.name }
            for child in children {
                try Task.checkCancellation()
                units += try await plan(child, at: destination.appending(child.name), in: fs, depth: depth + 1)
            }
            return units
        }
        guard item.kind == .file || item.kind == .symlink else { return [] }
        return [Unit(source: item, destination: destination, isDirectory: false)]
    }

    private static func existingItem(at path: RemotePath, in fs: any RemoteFileSystem) async throws -> RemoteItem? {
        do {
            return try await fs.stat(path)
        } catch let error as VaultError {
            if case .noSuchFile = error { return nil }
            throw error
        }
    }

    private static func freeName(for path: RemotePath, in fs: any RemoteFileSystem) async throws -> RemotePath {
        let names = Set(try await fs.list(path.parent).map(\.name))
        return path.parent.appending(UniqueName.copy(of: path.lastComponent, existing: names))
    }

    static func isRetriable(_ error: Error) -> Bool {
        guard let error = error as? VaultError else { return false }
        switch error {
        case .connectionLost, .notConnected, .connectionTimedOut, .hostUnreachable, .connectionRefused: return true
        default: return false
        }
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Resuming appends to what was copied before, so the source must still be the same file.
    private static func isUnchanged(_ source: RemoteItem, in fs: any RemoteFileSystem) async -> Bool {
        guard let current = try? await fs.stat(source.path) else { return false }
        return current.size == source.size && current.modified == source.modified
    }

    private func removePartial(_ job: Job) {
        guard let part = job.currentPart else { return }
        job.currentPart = nil
        let endpoint = job.destination
        Task.detached {
            if endpoint.isLocal {
                try? FileManager.default.removeItem(atPath: part.string)
            } else {
                try? await endpoint.fileSystem.delete(part, recursive: false)
            }
        }
    }

    private func finish(_ job: Job) {
        let status = job.snapshot.status
        for waiter in waiters.removeValue(forKey: job.id) ?? [] { waiter.resume(returning: status) }
    }

    private func dropUnusedBatches() {
        let used = Set(jobs.values.map(\.batch))
        batches = batches.filter { used.contains($0.key) }
    }

    private func publish() {
        continuation.yield(order.compactMap { jobs[$0]?.snapshot })
    }

    // MARK: Progress ticker

    private func startTicker() {
        guard ticker == nil else { return }
        let interval = tickInterval
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, await self.tick() else { return }
            }
        }
    }

    /// Samples progress and speed; returns false (and stops) when nothing runs.
    private func tick() -> Bool {
        let now = ContinuousClock.now
        var anyRunning = false
        for job in jobs.values where job.task != nil {
            anyRunning = true
            let bytes = job.completedBytes + job.counter.current
            if let last = job.lastSampleTime, job.snapshot.status == .running {
                let elapsed = now - last
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if seconds > 0 {
                    let instant = Double(max(0, bytes - job.lastSampleBytes)) / seconds
                    let previous = job.snapshot.bytesPerSecond
                    job.snapshot.bytesPerSecond = previous == 0 ? instant : previous * 0.7 + instant * 0.3
                }
            }
            job.lastSampleTime = now
            job.lastSampleBytes = bytes
            job.snapshot.transferredBytes = bytes
        }
        publish()
        if !anyRunning { ticker = nil }
        return anyRunning
    }
}

// MARK: - Internal state

struct Unit: Sendable {
    let source: RemoteItem
    let destination: RemotePath
    let isDirectory: Bool
}

private enum StopReason {
    case pause, cancel
}

private struct Batch {
    let resolver: ConflictResolver
    var applyToAll: ConflictAction?
    var asking: Task<ConflictResolution, Never>?
}

/// Mutable state of one transfer. Only touched on the manager's actor.
private final class Job {
    let id: UUID
    let batch: UUID
    let request: TransferRequest
    let source: TransferEndpoint
    let destination: TransferEndpoint
    let options: TransferOptions
    var snapshot: TransferSnapshot
    var units: [Unit]?
    var nextUnit = 0
    var completedBytes: Int64 = 0
    let counter = ProgressCounter()
    var task: Task<Void, Never>?
    var stopReason: StopReason?
    var createdDirectories: Set<RemotePath> = []
    /// Folders renamed by "keep both": everything below follows the new name.
    var redirects: [(from: RemotePath, to: RemotePath)] = []
    var skippedDirectories: [RemotePath] = []
    var currentPart: RemotePath?
    var lastSampleBytes: Int64 = 0
    var lastSampleTime: ContinuousClock.Instant?

    init(
        id: UUID, batch: UUID, request: TransferRequest, source: TransferEndpoint,
        destination: TransferEndpoint, options: TransferOptions, snapshot: TransferSnapshot
    ) {
        self.id = id
        self.batch = batch
        self.request = request
        self.source = source
        self.destination = destination
        self.options = options
        self.snapshot = snapshot
    }

    func redirected(_ path: RemotePath) -> RemotePath {
        for (from, to) in redirects.reversed() where path == from || path.isInside(from) {
            return RemotePath(to.string + path.string.dropFirst(from.string.count))
        }
        return path
    }

    func countSkipped(_ unit: Unit) {
        snapshot.filesSkipped += 1
        snapshot.filesDone += 1
        completedBytes += unit.source.size
    }
}

extension RemotePath {
    /// True for paths strictly below `folder`.
    func isInside(_ folder: RemotePath) -> Bool {
        string.hasPrefix(folder.isRoot ? "/" : folder.string + "/") && self != folder
    }
}
