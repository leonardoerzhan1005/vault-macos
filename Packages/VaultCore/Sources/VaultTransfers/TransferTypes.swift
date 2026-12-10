import Foundation
import VaultModels

/// One side of a transfer: a file system plus how to show it ("This Mac", "web-1").
public struct TransferEndpoint: Sendable {
    public let fileSystem: any RemoteFileSystem
    /// Local endpoints are read and written through plain file URLs.
    public let isLocal: Bool
    public let label: String

    public init(fileSystem: any RemoteFileSystem, isLocal: Bool, label: String) {
        self.fileSystem = fileSystem
        self.isLocal = isLocal
        self.label = label
    }
}

public enum TransferDirection: String, Sendable {
    case upload, download, copy

    init(source: TransferEndpoint, destination: TransferEndpoint) {
        switch (source.isLocal, destination.isLocal) {
        case (true, false): self = .upload
        case (false, true): self = .download
        default: self = .copy
        }
    }
}

/// What to do when the destination already has an item with the same name.
public enum ConflictAction: String, Sendable, CaseIterable {
    case replace
    case skip
    /// Keep both: the new item gets "name copy.ext".
    case keepBoth
    case replaceIfNewer
}

public struct ConflictResolution: Sendable, Equatable {
    public var action: ConflictAction
    /// Use the same answer for the rest of this batch.
    public var applyToAll: Bool

    public init(action: ConflictAction, applyToAll: Bool = false) {
        self.action = action
        self.applyToAll = applyToAll
    }
}

public struct TransferConflict: Sendable, Identifiable {
    public let id = UUID()
    public let source: RemoteItem
    public let existing: RemoteItem
    public let destinationLabel: String
}

/// Asked once per conflict (unless "apply to all"); usually shows a sheet.
public typealias ConflictResolver = @Sendable (TransferConflict) async -> ConflictResolution

/// One item to transfer and the full path it should get at the destination.
public struct TransferRequest: Sendable {
    public let item: RemoteItem
    public let destination: RemotePath

    public init(item: RemoteItem, destination: RemotePath) {
        self.item = item
        self.destination = destination
    }
}

public struct TransferOptions: Sendable {
    /// Write straight to the destination name instead of "name.vaultpart" + rename.
    /// Needed for Finder file promises, where only the promised URL is writable.
    public var writeDirectly = false
    /// Skip the conflict check (the destination is known to be free, as with file promises).
    public var assumeDestinationFree = false

    public init(writeDirectly: Bool = false, assumeDestinationFree: Bool = false) {
        self.writeDirectly = writeDirectly
        self.assumeDestinationFree = assumeDestinationFree
    }
}

public enum TransferStatus: Sendable, Equatable {
    case queued
    /// Listing folders to find out what to copy.
    case preparing
    case running
    case waitingForConnection(attempt: Int)
    case paused
    case completed
    /// Every file was skipped because of conflicts.
    case skipped
    case failed(String)
    case cancelled

    public var isFinished: Bool {
        switch self {
        case .completed, .skipped, .failed, .cancelled: true
        default: false
        }
    }

    /// Counts towards the Dock badge and blocks closing a window silently.
    public var isActive: Bool {
        switch self {
        case .queued, .preparing, .running, .waitingForConnection: true
        default: false
        }
    }
}

/// Immutable view of one transfer for the UI.
public struct TransferSnapshot: Sendable, Identifiable, Equatable {
    public let id: UUID
    /// Which window started it (the panel shows only its own).
    public let owner: UUID
    public let name: String
    public let isFolder: Bool
    public let direction: TransferDirection
    public let sourceLabel: String
    public let destinationLabel: String
    public let destination: RemotePath
    public var status: TransferStatus = .queued
    public var totalBytes: Int64 = 0
    public var transferredBytes: Int64 = 0
    public var bytesPerSecond: Double = 0
    public var filesTotal = 0
    public var filesDone = 0
    public var filesSkipped = 0
    public var currentFile: String?
    public let createdAt: Date
    public var finishedAt: Date?

    public var fraction: Double {
        if status == .completed { return 1 }
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(transferredBytes) / Double(totalBytes))
    }

    public var secondsRemaining: Double? {
        guard status == .running, bytesPerSecond > 1, totalBytes > transferredBytes else { return nil }
        return Double(totalBytes - transferredBytes) / bytesPerSecond
    }
}

/// Bytes of the file being transferred right now. Written by the file system's progress
/// callback on any thread, read by the manager's ticker; no task per chunk.
final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    func set(_ newValue: Int64) { lock.withLock { value = newValue } }
    var current: Int64 { lock.withLock { value } }
}
