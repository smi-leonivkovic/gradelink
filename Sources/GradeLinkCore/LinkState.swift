/// Turns single probes into connect and disconnect events. One probe is enough to connect;
/// it takes three misses to disconnect, so a hiccup doesn't tear the display down.
public struct LinkState: Sendable {
    public private(set) var present = false
    private var misses = 0

    public init() {}

    /// Returns the new state when it changed.
    public mutating func update(reachable: Bool) -> Bool? {
        if reachable {
            misses = 0
            guard !present else { return nil }
            present = true
            return true
        }
        guard present else { return nil }
        misses += 1
        guard misses >= 3 else { return nil }
        present = false
        misses = 0
        return false
    }
}
