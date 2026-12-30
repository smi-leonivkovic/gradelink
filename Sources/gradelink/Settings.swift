import Foundation
import GradeLinkCore

/// What the menu bar item on this Mac can change. The window runs in its own process and reads the same values.
enum Settings {
    private static var defaults: UserDefaults { .standard }

    /// Opens the window when Resolve starts and closes it when Resolve quits.
    static var followsResolve: Bool {
        get { defaults.bool(forKey: "followsResolve") }
        set { defaults.set(newValue, forKey: "followsResolve") }
    }

    /// Picks GradeLink as clean feed without a press on the button.
    static var picksFeed: Bool {
        get { defaults.bool(forKey: "picksFeed") }
        set { defaults.set(newValue, forKey: "picksFeed") }
    }

    static var staysOnTop: Bool {
        get { defaults.object(forKey: "staysOnTop") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "staysOnTop") }
    }

    static var snaps: Bool {
        get { defaults.object(forKey: "snaps") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "snaps") }
    }

    static let rates: [(hz: Int, title: String)] = [(48, "24 fps (48 Hz)"), (50, "25 or 50 fps (50 Hz)"), (60, "30 or 60 fps (60 Hz)")]
    static var rate: Int {
        get { rates.map(\.hz).first { $0 == defaults.integer(forKey: "rate") } ?? 50 }
        set { defaults.set(newValue, forKey: "rate") }
    }

    static var isHDR: Bool {
        get { defaults.bool(forKey: "localHDR") }
        set { defaults.set(newValue, forKey: "localHDR") }
    }

    /// Which window opens with Resolve.
    static var window: StreamFormat {
        get { defaults.string(forKey: "window").flatMap(StreamFormat.init(rawValue:)).flatMap { $0.isWindowed ? $0 : nil } ?? .wide }
        set { defaults.set(newValue.rawValue, forKey: "window") }
    }

    /// Tells the running window. The object says what to do.
    static let changed = Notification.Name("digital.smi.gradelink.settings")
    static let layoutPrefix = "layout:"

    static let formatPrefix = "format:"
    /// The window changed its format itself. The object is the new one.
    static let formatChanged = Notification.Name("digital.smi.gradelink.format")

    static func tellWindow(_ what: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(changed, object: what, userInfo: nil, deliverImmediately: true)
    }
}
