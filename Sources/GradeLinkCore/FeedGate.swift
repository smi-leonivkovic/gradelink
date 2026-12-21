/// Decides whether a captured frame may go out. Resolve hides its clean feed whenever another
/// app is in front; the display then shows the bare desktop, so the last picture is held instead.
public struct FeedGate: Sendable {
    /// Frames composited just before the feed came back can still show the desktop.
    static let settle = 0.12
    /// Resolve in front without a feed for this long means it was switched off on purpose.
    static let release = 1.5

    private var visibleSince: Double?
    private var activeSince: Double?

    public init() {}

    /// `feedVisible` is nil when Resolve has no clean feed on the display.
    public mutating func passes(feedVisible: Bool?, resolveActive: Bool, now: Double) -> Bool {
        activeSince = resolveActive ? activeSince ?? now : nil
        guard let feedVisible else {
            visibleSince = nil
            return true
        }
        if feedVisible {
            let since = visibleSince ?? now
            visibleSince = since
            return now - since >= Self.settle
        }
        visibleSince = nil
        guard let activeSince else { return false }
        return now - activeSince >= Self.release
    }
}
