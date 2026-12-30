import ApplicationServices
import Cocoa
import GradeLinkCore

/// Keeps the GradeLink display for Resolve. macOS treats it like any monitor: it puts windows there that were on it
/// before, and window managers tile onto it. Nobody can see them there, so they go back to a real screen.
@MainActor
final class DisplayGuard {
    private struct Stray {
        let id: CGWindowID, pid: pid_t, app: String, frame: CGRect
    }

    private let queue = DispatchQueue(label: "digital.smi.gradelink.guard")
    private var isBusy = false
    private var lastCheck = 0.0
    private var attempts: [CGWindowID: Int] = [:]
    private var askedForPermission = false

    static func isResolve(_ window: [CFString: Any]) -> Bool { (window[kCGWindowOwnerName] as? String)?.contains("Resolve") == true }

    private static func frame(of window: [CFString: Any]) -> CGRect? {
        (window[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    private static var displays: (ours: [CGRect], real: [CGRect]) {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        let all = ids.prefix(Int(count))
        return (all.filter { CGDisplayVendorNumber($0) == 0x474C }.map(CGDisplayBounds), all.filter { CGDisplayVendorNumber($0) != 0x474C }.map(CGDisplayBounds))
    }

    /// Under Resolve's feed window if there is one, else to a corner.
    static func place(_ display: CGDirectDisplayID) {
        let bounds = CGDisplayBounds(display), others = displays.real
        let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let feed = windows.lazy.filter { isResolve($0) && ($0[kCGWindowLayer] as? Int ?? 0) >= 1000 }.compactMap(frame(of:)).first { $0.width >= 300 && $0.height >= 300 }
        let spot: CGPoint?
        if let feed {
            guard !bounds.contains(feed) else { return }
            spot = DisplayPlacement.under(feed: feed, size: bounds.size, beside: others)
        } else {
            guard !DisplayPlacement.isCorner(bounds, beside: others) else { return }
            spot = DisplayPlacement.corner(for: bounds.size, beside: others)
        }
        guard let spot else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else { return }
        CGConfigureDisplayOrigin(config, display, Int32(spot.x), Int32(spot.y))
        let result = CGCompleteDisplayConfiguration(config, .permanently)
        log(result == .success ? "Moved the GradeLink display \(feed == nil ? "to a corner" : "under Resolve's feed window")" : "Could not move the GradeLink display (\(result.rawValue))")
    }

    /// Runs on the capture timer, looks twice a second.
    func check() {
        let now = CACurrentMediaTime()
        // Not in the middle of a drag, that would pull the window out of someone's hand.
        guard !isBusy, now - lastCheck >= 0.5, NSEvent.pressedMouseButtons == 0 else { return }
        lastCheck = now
        let ours = Self.displays.ours
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let strays = windows.compactMap { window -> Stray? in
            guard window[kCGWindowLayer] as? Int == 0, !Self.isResolve(window), let frame = Self.frame(of: window), frame.width > 60, frame.height > 60,
                  let pid = window[kCGWindowOwnerPID] as? pid_t, pid != getpid(), let id = (window[kCGWindowNumber] as? NSNumber)?.uint32Value,
                  ours.contains(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { return nil }
            return Stray(id: id, pid: pid, app: window[kCGWindowOwnerName] as? String ?? "?", frame: frame)
        }
        let ids = Set(strays.map(\.id))
        attempts = attempts.filter { ids.contains($0.key) }
        let open = strays.filter { attempts[$0.id, default: 0] < 5 }
        guard !open.isEmpty else { return }
        guard AXIsProcessTrusted() else {
            if !askedForPermission {
                askedForPermission = true
                log("Windows of other apps are on the GradeLink display: \(Set(open.map(\.app)).sorted()). Moving them back needs Accessibility.")
                CleanFeedPicker.askForPermission()
            }
            return
        }
        guard let area = Self.targetArea else { return }
        for stray in open { attempts[stray.id, default: 0] += 1 }
        let tries = attempts
        isBusy = true
        // An app that hangs must not hold up the picture.
        queue.async { [weak self] in
            for stray in open {
                guard let display = ours.first(where: { $0.contains(CGPoint(x: stray.frame.midX, y: stray.frame.midY)) }) else { continue }
                if Self.move(stray, to: DisplayPlacement.rescued(stray.frame, from: display, to: area)) {
                    log("Moved a window of \(stray.app) off the GradeLink display")
                } else if tries[stray.id] == 5 {
                    log("A window of \(stray.app) stays on the GradeLink display, it can't be moved")
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.isBusy = false } }
        }
    }

    /// The screen with the pointer, else the main one. Without menu bar and Dock, origin at the top left.
    private static var targetArea: CGRect? {
        let real = NSScreen.screens.filter { CGDisplayVendorNumber($0.displayID) != 0x474C }
        guard let screen = real.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? real.first, let first = NSScreen.screens.first else { return nil }
        let area = screen.visibleFrame
        return CGRect(x: area.minX, y: first.frame.height - area.maxY, width: area.width, height: area.height)
    }

    nonisolated private static func move(_ stray: Stray, to target: CGRect) -> Bool {
        let app = AXUIElementCreateApplication(stray.pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var list: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success, let windows = list as? [AXUIElement],
              let window = windows.first(where: { frame(of: $0).map { abs($0.minX - stray.frame.minX) < 3 && abs($0.minY - stray.frame.minY) < 3 } ?? false }) else { return false }
        // A full-screen window sits in its own space and ignores a new position.
        AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        var origin = target.origin, size = target.size
        guard let position = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else { return false }
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
        if target.size != stray.frame.size { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent) }
        return moved && frame(of: window).map { abs($0.minX - target.minX) < 50 && abs($0.minY - target.minY) < 50 } ?? false
    }

    nonisolated private static func frame(of window: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, extent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &extent) == .success,
              let position, let extent, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(extent) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin), AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
