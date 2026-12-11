import Foundation

/// Which keys (sites, servers) are being checked right now. A request for a key that's
/// already in flight is dropped, so overlapping triggers (timer, "Check Now", a new audit)
/// never check the same site twice at once and count one failure as two.
public struct InFlight<Key: Hashable & Sendable>: Sendable {
    public private(set) var keys: Set<Key> = []

    public init() {}

    public var isEmpty: Bool { keys.isEmpty }

    /// Marks the free ones busy and returns them, in the given order.
    public mutating func claim(_ candidates: [Key]) -> [Key] {
        var claimed: [Key] = []
        for key in candidates where !keys.contains(key) {
            keys.insert(key)
            claimed.append(key)
        }
        return claimed
    }

    public mutating func release(_ done: some Sequence<Key>) {
        keys.subtract(done)
    }
}
