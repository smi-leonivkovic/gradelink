/// Offset between the two Macs' clocks. Keeps the sample with the shortest round trip
/// of the last few, because pings that queue behind a frame are skewed.
public struct ClockSync: Sendable {
    private var samples: [(offset: Double, roundTrip: Double)] = []
    private let window: Int

    public init(window: Int = 20) { self.window = window }

    public mutating func add(pingSent: Double, remote: Double, pongReceived: Double) {
        samples.append((remote - (pingSent + pongReceived) / 2, pongReceived - pingSent))
        if samples.count > window { samples.removeFirst() }
    }

    /// Remote clock minus local clock, in seconds.
    public var offset: Double? { samples.min { $0.roundTrip < $1.roundTrip }?.offset }
}
