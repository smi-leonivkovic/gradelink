import Carbon.HIToolbox
import Cocoa
import GradeLinkCore

/// MacBook: switches the receiver on and off from the menu bar. While the picture is on it covers the
/// menu bar, so ⌃⌥⌘G switches as well. The receiver runs as its own process: switching off quits it the
/// usual way, which puts the MacBook's display mode and preset back.
@MainActor
final class MenuSwitch: NSObject {
    nonisolated static let onNotification = Notification.Name("digital.smi.gradelink.on")
    nonisolated static let offNotification = Notification.Name("digital.smi.gradelink.off")
    nonisolated private static let pidFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/GradeLink/menu.pid")
    private static weak var current: MenuSwitch?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let toggleItem = NSMenuItem(title: "GradeLink on (picture from the Studio)", action: #selector(toggle), keyEquivalent: "g")
    private let localItems = [StreamFormat.vertical, .wide].map { format in
        let item = NSMenuItem(title: "This MacBook: \(format == .vertical ? "vertical window, 9:16" : "wide window, 16:9")", action: #selector(toggleLocal), keyEquivalent: "")
        item.representedObject = format.rawValue
        return item
    }
    private var receiver: Process?
    /// What the running child shows: nil for the Studio's picture, else the local format.
    private var running: StreamFormat?
    private var hotKey: EventHotKeyRef?

    /// Whether a menu bar instance runs, so `gradelink on` and `off` have someone to tell.
    nonisolated static func isRunning() -> Bool {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text) else { return false }
        return kill(pid, 0) == 0
    }

    nonisolated static func post(_ name: Notification.Name) {
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil, deliverImmediately: true)
    }

    override init() {
        super.init()
        toggleItem.keyEquivalentModifierMask = [.control, .option, .command]
        toggleItem.target = self
        let menu = NSMenu()
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        for item in localItems {
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit GradeLink", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        item.menu = menu
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(switchOn), name: Self.onNotification, object: nil)
        center.addObserver(self, selector: #selector(switchOff), name: Self.offNotification, object: nil)
        registerHotKey()
        try? FileManager.default.createDirectory(at: Self.pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(getpid()).write(to: Self.pidFile, atomically: true, encoding: .utf8)
        update()
    }

    @objc func toggle() {
        if receiver == nil { switchOn() } else { switchOff() }
    }

    /// Resolve on this MacBook: GradeLink makes its own display here and shows it in a window.
    @objc private func toggleLocal(_ item: NSMenuItem) {
        guard let format = (item.representedObject as? String).flatMap(StreamFormat.init(rawValue:)) else { return }
        if let receiver {
            let same = running == format
            receiver.terminate()
            receiver.waitUntilExit()
            if same { return }
        }
        launch(["local", "--format", format.rawValue], showing: format)
    }

    @objc func switchOn() {
        guard receiver == nil else { return }
        launch(["receive"], showing: nil)
    }

    private func launch(_ arguments: [String], showing format: StreamFormat?) {
        guard receiver == nil, let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // The receiver's own menu bar item would be a second icon.
        process.environment = ProcessInfo.processInfo.environment.merging(["GRADELINK_NO_STATUS_ITEM": "1"]) { $1 }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended() } }
        }
        do {
            try process.run()
            receiver = process
            running = format
        } catch {
            log("Receiver: \(error)")
        }
        update()
    }

    /// SIGTERM: the receiver puts the display back before it quits.
    @objc func switchOff() { receiver?.terminate() }

    func stop() {
        receiver?.terminate()
        receiver?.waitUntilExit()
        try? FileManager.default.removeItem(at: Self.pidFile)
    }

    /// Also when the receiver quits by itself: Esc, or 3 seconds after the Studio stopped sending.
    private func ended() {
        receiver = nil
        running = nil
        update()
    }

    private func update() {
        let on = receiver != nil
        toggleItem.state = on && running == nil ? .on : .off
        for item in localItems { item.state = on && item.representedObject as? String == running?.rawValue ? .on : .off }
        item.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "GradeLink")
        item.button?.appearsDisabled = !on
        item.button?.toolTip = on ? "GradeLink is on (⌃⌥⌘G switches it off)" : "GradeLink is off"
    }

    /// A Carbon hot key works whichever app is in front and needs no Accessibility permission.
    private func registerHotKey() {
        Self.current = self
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { MenuSwitch.current?.toggle() } }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x474C_4E4B), id: 1) // "GLNK"
        RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey | cmdKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }
}
