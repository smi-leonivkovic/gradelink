/// Remembers a picture that surely shows the clean feed. The first desktop frame can arrive before
/// macOS reports the feed as hidden, so a frame only counts once the feed was still visible later.
public struct HoldBuffer<Frame> {
    static var confirmAfter: Double { 0.25 }

    public private(set) var safe: Frame?
    private var candidate: (frame: Frame, time: Double)?
    private var newest: (frame: Frame, time: Double)?

    public init() {}

    /// A frame went out while the feed was visible.
    public mutating func sent(_ frame: Frame, now: Double) {
        newest = (frame, now)
        if candidate == nil { candidate = newest }
    }

    /// Call regularly while the feed is visible.
    public mutating func stillVisible(now: Double) {
        guard let candidate, now - candidate.time >= Self.confirmAfter else { return }
        safe = candidate.frame
        self.candidate = newest.flatMap { $0.time > candidate.time ? $0 : nil }
    }

    /// The feed is gone. Returns the picture to go back to; anything unconfirmed may be the desktop.
    public mutating func hidden() -> Frame? {
        candidate = nil
        newest = nil
        return safe
    }
}
