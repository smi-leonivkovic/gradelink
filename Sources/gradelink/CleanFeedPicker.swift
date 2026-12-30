import ApplicationServices
import Cocoa
import GradeLinkCore

/// Chooses Workspace > Video Clean Feed > GradeLink in Resolve for the button in the window.
/// Resolve has no scripting call for this, so it presses the menu item through Accessibility.
@MainActor
final class CleanFeedPicker {
    private var attempt: Task<Void, Never>?
    private var autoPicked = false
    private var lastStatus: FeedStatus?

    private enum Outcome {
        case picked
        /// Worth another try: Resolve lists a new display only after a moment.
        case notYet(String)
        /// An outdated choice was switched off, the next try picks again.
        case cleared
    }

    /// Call on every change of the feed. Picks once per start of Resolve: whoever switches the feed off there wants it off.
    func follow(_ status: FeedStatus) {
        lastStatus = status
        switch status {
        case .resolveClosed: autoPicked = false
        case .live: autoPicked = true
        case .notPicked where Settings.picksFeed && !autoPicked:
            autoPicked = true
            pickQuietly()
        default: break
        }
    }

    /// The setting: no questions, no messages, and Resolve stays where it is. Waits long, since the menu exists only with a project open.
    private func pickQuietly() {
        attempt?.cancel()
        attempt = Task { @MainActor in
            if !AXIsProcessTrusted() { log("Automatic clean feed: waiting for the Accessibility permission") }
            var clearing = true
            for _ in 0 ..< 300 {
                if Task.isCancelled { return }
                guard AXIsProcessTrusted() else {
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                switch Self.tryOnce(clearing: clearing) {
                case .picked: return log("Automatic clean feed: GradeLink is picked in Resolve")
                case .cleared: clearing = false
                case .notYet: break
                }
                try? await Task.sleep(for: .seconds(2))
            }
            log("Automatic clean feed: gave up after 10 minutes")
        }
    }

    /// macOS asks by itself, once.
    static func askForPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }

    /// The setting was switched on or off.
    func settingChanged() {
        guard Settings.picksFeed else { return cancel() }
        if let lastStatus { follow(lastStatus) }
    }

    func cancel() { attempt?.cancel() }

    /// `report` gets a short line to show, nil once the feed is on GradeLink.
    func pick(report: @escaping @MainActor (String?) -> Void) {
        attempt?.cancel()
        attempt = Task { @MainActor in
            guard Self.resolve != nil else { return report("Open DaVinci Resolve first.") }
            // Shows macOS's own question the first time.
            if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) {
                log("Clean feed button: waiting for the Accessibility permission")
                report("Allow GradeLink under Accessibility\nSystem Settings > Privacy & Security. It goes on by itself after that.")
                let end = CACurrentMediaTime() + 180
                while !AXIsProcessTrusted() {
                    guard !Task.isCancelled else { return }
                    guard CACurrentMediaTime() < end else { return report("No Accessibility permission. Choose Workspace > Video Clean Feed > GradeLink in Resolve yourself.") }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            report("Switching the clean feed in Resolve")
            var problem = "Resolve didn't react. Try again."
            var clearing = true
            for _ in 0 ..< 8 {
                guard !Task.isCancelled else { return }
                switch Self.tryOnce(clearing: clearing) {
                case .picked:
                    log("Clean feed button: GradeLink is picked in Resolve")
                    // Resolve shows the feed only while it is in front.
                    Self.bringResolveToFront()
                    return report(nil)
                case let .notYet(why): problem = why
                case .cleared: clearing = false
                }
                try? await Task.sleep(for: .seconds(1))
            }
            log("Clean feed button: \(problem)")
            report(problem)
        }
    }

    nonisolated static func isResolve(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier?.hasPrefix("com.blackmagic-design.DaVinciResolve") == true || app.localizedName == "DaVinci Resolve"
    }

    static var resolve: NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && isResolve($0) }
    }

    /// GradeLink itself is never in front, and macOS may ignore `activate()` from such an app. Opening it again works.
    static func bringResolveToFront() {
        guard let url = resolve?.bundleURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { log("Resolve to front: \(error)") }
        }
    }

    private static func tryOnce(clearing: Bool) -> Outcome {
        guard let app = resolve else { return .notYet("Resolve isn't open.") }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 2)
        // By name only. Other Resolve menus list displays too, and picking there would move its main window.
        guard let bar = element(root, kAXMenuBarAttribute), let workspace = item(in: bar, titled: { $0 == "Workspace" }),
              let feedMenu = item(in: children(workspace).first, titled: { $0 == "Video Clean Feed" }) else {
            return .notYet("Can't find Workspace > Video Clean Feed in Resolve. The button needs Resolve in English, with a project open.")
        }
        guard let entry = item(in: children(feedMenu).first, titled: { $0.contains("GradeLink") }) else {
            return .notYet("Resolve doesn't list GradeLink yet. Try again, or restart Resolve.")
        }
        if let mark = attribute(entry, kAXMenuItemMarkCharAttribute) as? String, !mark.isEmpty {
            guard clearing else { return .picked }
            // Checked, yet no feed that fits: Resolve still uses the size of an earlier display. Off and on again fixes that.
            let entries = children(feedMenu).first.map(children) ?? []
            let off = entries.first { ["Off", "None"].contains(attribute($0, kAXTitleAttribute) as? String) } ?? entry
            log("Clean feed: switching the old choice off first, menu: \(entries.compactMap { attribute($0, kAXTitleAttribute) as? String })")
            AXUIElementPerformAction(off, kAXPressAction as CFString)
            return .cleared
        }
        if attribute(entry, kAXEnabledAttribute) as? Bool == false { return .notYet("GradeLink is greyed out in Resolve. Its main window may be on that display.") }
        let result = AXUIElementPerformAction(entry, kAXPressAction as CFString)
        // Resolve can be too busy switching to answer in time. The next round reads the check mark.
        return result == .success ? .picked : .notYet("Resolve didn't react (\(result.rawValue)). Try again.")
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] { attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

    private static func item(in menu: AXUIElement?, titled matches: (String) -> Bool) -> AXUIElement? {
        menu.map(children)?.first { (attribute($0, kAXTitleAttribute) as? String).map(matches) ?? false }
    }
}
