import Cocoa

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(Date().formatted(.iso8601.time(includingFractionalSeconds: false))) \(message)\n".utf8))
}

extension NSScreen {
    static func with(id: CGDirectDisplayID) -> NSScreen? {
        screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }
}

func displayModes(_ id: CGDirectDisplayID) -> [CGDisplayMode] {
    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    return CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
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

final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
