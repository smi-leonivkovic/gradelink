/// Decides whether a captured frame may go out. Resolve hides its clean feed whenever another
/// app is in front; the display then shows the bare desktop, so the last picture is held instead.
public struct FeedGate: Sendable {
    /// Frames composited just before the feed came back can still show the desktop.
    static let settle = 0.12
    /// Resolve in front without a feed for this long means it was switched off on purpose.
    static let release = 1.5
    /// Mission Control and App Exposé fade out for about this long after their window is gone.
    static let overlayFade = 0.7

    private var visibleSince: Double?
    private var activeSince: Double?
    private var overlayEnd = -Double.infinity
    /// Set when the display shows nothing but Resolve's feed (GradeLink on the same Mac):
    /// without a feed window there is only the desktop, so nothing goes out.
    public var requiresFeed = false

    public init(requiresFeed: Bool = false) { self.requiresFeed = requiresFeed }

    /// `feedVisible` is nil when Resolve has no clean feed on the display.
    /// `overlay`: Mission Control or App Exposé is up. They draw over the feed, which still counts as visible.
    public mutating func passes(feedVisible: Bool?, resolveActive: Bool, overlay: Bool = false, now: Double) -> Bool {
        if overlay { overlayEnd = now }
        activeSince = resolveActive ? activeSince ?? now : nil
        guard let feedVisible else {
            visibleSince = nil
            return !requiresFeed
        }
        if now - overlayEnd < Self.overlayFade {
            visibleSince = nil
            activeSince = nil
            return false
        }
        if feedVisible {
            let since = visibleSince ?? now
            visibleSince = since
            return now - since >= Self.settle
        }
        visibleSince = nil
        guard let activeSince, !requiresFeed else { return false }
        return now - activeSince >= Self.release
    }
}
