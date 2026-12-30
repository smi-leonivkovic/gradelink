import Cocoa
import GradeLinkCore

let logFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/GradeLink.log")
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

/// Opened with O_APPEND, so several GradeLink processes can share the file. Starts over at 1 MB.
private let logDescriptor: Int32 = {
    let path = logFile.path
    try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size > 1 << 20 { truncate(path, 0) }
    return open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
}()

func log(_ message: String) {
    let line = Data("\(Date().formatted(.iso8601.dateSeparator(.dash).time(includingFractionalSeconds: false))) \(message)\n".utf8)
    try? FileHandle.standardError.write(contentsOf: line)
    guard logDescriptor >= 0 else { return }
    _ = line.withUnsafeBytes { write(logDescriptor, $0.baseAddress, $0.count) }
}

/// Held while the process lives. macOS releases it after a crash too, unlike a PID file.
enum InstanceLock {
    nonisolated(unsafe) private static var held: [String: Int32] = [:]

    private static func lock(_ name: String) -> Int32? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/GradeLink")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = open(folder.appendingPathComponent("\(name).lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); return nil }
        return file
    }

    static func acquire(_ name: String) -> Bool {
        guard let file = lock(name) else { return false }
        held[name] = file
        return true
    }

    static func isTaken(_ name: String) -> Bool {
        guard let file = lock(name) else { return true }
        close(file)
        return false
    }
}

struct ScreenRecordingMissing: Error, CustomStringConvertible {
    let description = "GradeLink needs Screen Recording. Switch it on under System Settings > Privacy & Security > Screen & System Audio Recording, then start again."
}

@MainActor
func showProblem(_ error: Error) {
    let alert = NSAlert()
    alert.messageText = error is ScreenRecordingMissing ? "Allow Screen Recording" : "GradeLink can't start"
    alert.informativeText = "\(error)"
    if error is ScreenRecordingMissing { alert.addButton(withTitle: "Open System Settings") }
    alert.addButton(withTitle: "Close")
    alert.window.level = .floating
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn, error is ScreenRecordingMissing,
       let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(settings)
    }
}

/// Asks for the other Mac's address. nil: cancelled.
@MainActor
func askForAddress(current: String?) -> String? {
    var text = current ?? ""
    while true {
        let alert = NSAlert()
        alert.messageText = "Thunderbolt address of the MacBook"
        alert.informativeText = "Connect both Macs with a Thunderbolt cable and open GradeLink on the MacBook. Its menu shows the address, for example 169.254.10.2."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = text
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        text = field.stringValue.trimmingCharacters(in: .whitespaces)
        var parsed = in_addr()
        if inet_pton(AF_INET, text, &parsed) == 1 { return text }
        NSSound.beep()
    }
}

/// Starts a fresh copy and quits this one.
@MainActor
func relaunch() {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
        if let error { log("Restart: \(error)") }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static var builtIn: NSScreen? { screens.first { CGDisplayIsBuiltin($0.displayID) != 0 } }

    /// Never a GradeLink display: a window there would show itself.
    static var forWindow: NSScreen? { builtIn ?? screens.first { CGDisplayVendorNumber($0.displayID) != 0x474C } }

    static func with(id: CGDirectDisplayID) -> NSScreen? {
        screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }
}

func displayModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    return CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
}

/// Not `CGDisplayIsOnline`: that also says yes to displays that are gone.
func isOnline(_ id: CGDirectDisplayID) -> Bool {
    var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
    CGGetOnlineDisplayList(32, &ids, &count)
    return ids.prefix(Int(count)).contains(id)
}

/// Waits on the main actor until `condition` holds.
@MainActor
func wait(upTo seconds: Double, until condition: () -> Bool) async -> Bool {
    let end = Date(timeIntervalSinceNow: seconds)
    while !condition() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// A panel, so clicking or dragging it leaves the app in front where it is.
final class KeyWindow: NSPanel {
    /// Off in a window: Resolve keeps its shortcuts.
    var takesKeyboard = true
    override var canBecomeKey: Bool { takesKeyboard }
    /// Panels report themselves as floating palettes, which window managers such as Rectangle leave alone.
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .standardWindow }
}

extension NSMenuItem {
    convenience init(_ title: String, _ action: Selector?, symbol: String, target: AnyObject?) {
        self.init(title: title, action: action, keyEquivalent: "")
        self.target = target
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }
}

extension WindowLayout {
    /// The same list in the menu bar and in the window's own menu.
    @MainActor
    static func menuItems(target: AnyObject, action: Selector) -> [NSMenuItem] {
        allCases.map { layout in
            let entry = NSMenuItem(layout.title, action, symbol: layout.symbol, target: target)
            entry.representedObject = layout.rawValue
            return entry
        }
    }
}
