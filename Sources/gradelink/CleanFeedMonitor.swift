import Cocoa
import GradeLinkCore

/// Watches Resolve's clean-feed window on the virtual display.
final class CleanFeedMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = FeedGate()
    private var windowID: CGWindowID?
    private var resolveActive = false
    private var bypassed = false
    private var overlay = false
    /// Where on the display Resolve draws, from the top left. Stays when the feed goes away.
    @MainActor private(set) var area: CGRect?
    private var resolveRunning = false
    private var activeSince: Double?

    /// The test pattern has its own window and needs no Resolve.
    func setBypassed(_ value: Bool) { lock.withLock { bypassed = value } }

    /// GradeLink on the same Mac: the display holds nothing but the feed, never send it without one.
    func setRequiresFeed(_ value: Bool) { lock.withLock { gate.requiresFeed = value } }

    /// Finds the window. Lists every window, so it runs on the timer and not per frame.
    @MainActor
    func refresh(display: CGDirectDisplayID) {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let running = NSWorkspace.shared.runningApplications.contains { $0.activationPolicy == .regular && $0.localizedName?.contains("DaVinci Resolve") == true }
        let bounds = CGDisplayBounds(display)
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let onlyOnDisplay = lock.withLock { gate.requiresFeed }
        let feed = windows.first { window in
            guard (window[kCGWindowOwnerName] as? String)?.contains("Resolve") == true, (window[kCGWindowLayer] as? Int ?? 0) >= 1000,
                  let rect = window[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: rect) else { return false }
            // Resolve keeps the size of its feed window when the display gets another one, so on one Mac it may be smaller.
            return frame == bounds || onlyOnDisplay && bounds.contains(frame) && frame.width >= 300 && frame.height >= 300
        }
        // On a MacBook an Offscreen Wallpaper Window can sit on the built-in display all the time.
        // On the same Mac only overlays that cover the GradeLink display count.
        let isOverlay = windows.contains { window in
            guard window[kCGWindowIsOnscreen] as? Bool == true, let name = window[kCGWindowName] as? String,
                  name == "ExposeShieldWindow" || name == "Offscreen Wallpaper Window" else { return false }
            guard onlyOnDisplay else { return true }
            guard let rect = window[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: rect) else { return false }
            return frame.intersects(bounds)
        }
        if let rect = feed?[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: rect) {
            area = frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        }
        lock.withLock {
            overlay = isOverlay
            resolveRunning = running
            activeSince = front.contains("Resolve") ? activeSince ?? CACurrentMediaTime() : nil
            resolveActive = front.contains("Resolve")
            windowID = (feed?[kCGWindowNumber] as? NSNumber)?.uint32Value
        }
    }

    var status: FeedStatus {
        let (id, running, since) = lock.withLock { (windowID, resolveRunning, activeSince) }
        return FeedStatus(resolveRunning: running, feedVisible: id.flatMap(Self.isOnScreen), activeFor: since.map { CACurrentMediaTime() - $0 })
    }

    func passes() -> Bool {
        let (id, isBypassed) = lock.withLock { (windowID, bypassed) }
        if isBypassed { return true }
        let visible = id.flatMap(Self.isOnScreen)
        return lock.withLock { gate.passes(feedVisible: visible, resolveActive: resolveActive, overlay: overlay, now: CACurrentMediaTime()) }
    }

    private static func isOnScreen(_ id: CGWindowID) -> Bool? {
        var value = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &value, 1, nil),
              let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[CFString: Any]])?.first else { return nil }
        return info[kCGWindowIsOnscreen] as? Bool ?? false
    }
}
