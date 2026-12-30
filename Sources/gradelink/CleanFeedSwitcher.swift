import ApplicationServices
import Cocoa

/// Picks Workspace > Video Clean Feed > GradeLink in Resolve, so a new GradeLink display gets the picture
/// without a trip to the menu. Resolve has no scripting call for this, so it goes through Accessibility.
@MainActor
final class CleanFeedSwitcher {
    private let displayName: String
    private var launchObserver: NSObjectProtocol?
    private var attempt: Task<Void, Never>?
    private var askedForPermission = false

    init(displayName: String) {
        self.displayName = displayName
        launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app.map(Self.isResolve) == true else { return }
            // Resolve needs a while before its menus exist.
            MainActor.assumeIsolated { self?.switchOn(within: 90) }
        }
    }

    func stop() {
        attempt?.cancel()
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
    }

    /// Tries for `seconds`: Resolve lists a new display only after a moment.
    func switchOn(within seconds: Double = 15) {
        attempt?.cancel()
        attempt = Task { @MainActor [weak self] in
            let end = CACurrentMediaTime() + seconds
            var last = ""
            while !Task.isCancelled, CACurrentMediaTime() < end {
                guard let self else { return }
                let result = self.tryOnce()
                if result == "on" { return }
                if result != last { log("Clean feed: \(result)") }
                last = result
                if result == "no permission" { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    nonisolated private static func isResolve(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier?.hasPrefix("com.blackmagic-design.DaVinciResolve") == true || app.localizedName?.contains("DaVinci Resolve") == true
    }

    /// Returns "on" when the feed is on GradeLink, otherwise why not.
    private func tryOnce() -> String {
        guard let app = NSWorkspace.shared.runningApplications.first(where: Self.isResolve) else { return "Resolve isn't running" }
        guard AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): !askedForPermission] as CFDictionary) else {
            askedForPermission = true
            return "no permission"
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let bar: AXUIElement = Self.value(root, kAXMenuBarAttribute),
              let workspace = Self.item(in: bar, titled: { $0 == "Workspace" }),
              let feedMenu = Self.item(in: Self.submenu(workspace), titled: { $0 == "Video Clean Feed" }) else {
            return "no Workspace > Video Clean Feed menu"
        }
        guard let entry = Self.item(in: Self.submenu(feedMenu), titled: { $0.contains(self.displayName) }) else {
            return "Resolve doesn't list \(displayName) yet"
        }
        let mark: String? = Self.value(entry, kAXMenuItemMarkCharAttribute)
        if mark?.isEmpty == false { return "on" }
        if Self.value(entry, kAXEnabledAttribute) as Bool? == false {
            return "\(displayName) is greyed out in Resolve (its main window may be on that display)"
        }
        guard AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success else { return "the menu item didn't react" }
        log("Clean feed switched to \(displayName) in Resolve")
        return "on"
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func children(_ element: AXUIElement?) -> [AXUIElement] {
        guard let element else { return [] }
        return value(element, kAXChildrenAttribute) ?? []
    }

    /// A menu bar item or menu item holds its menu as the only child.
    private static func submenu(_ element: AXUIElement) -> AXUIElement? { children(element).first }

    private static func item(in menu: AXUIElement?, titled matches: (String) -> Bool) -> AXUIElement? {
        children(menu).first { (value($0, kAXTitleAttribute) as String?).map(matches) ?? false }
    }
}
