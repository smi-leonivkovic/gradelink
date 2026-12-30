import Carbon.HIToolbox
import Cocoa
import GradeLinkCore
import ServiceManagement

/// MacBook: switches the receiver on and off from the menu bar. While the picture is on it covers the
/// menu bar, so ⌃⌥⌘G switches as well. The receiver runs as its own process: switching off quits it the
/// usual way, which puts the MacBook's display mode and preset back.
@MainActor
final class MenuSwitch: NSObject {
    nonisolated static let onNotification = Notification.Name("digital.smi.gradelink.on")
    nonisolated static let offNotification = Notification.Name("digital.smi.gradelink.off")
    private static weak var current: MenuSwitch?

    private enum Choice: Equatable {
        /// Full screen, the picture comes from another Mac.
        case remote
        /// Resolve runs here, its clean feed goes into a window.
        case local(StreamFormat)

        var name: String {
            switch self {
            case .remote: "remote"
            case let .local(format): format.rawValue
            }
        }

        init?(name: String) {
            if name == "remote" { self = .remote; return }
            guard let format = StreamFormat(rawValue: name), format.isWindowed else { return nil }
            self = .local(format)
        }

        var arguments: [String] {
            switch self {
            case .remote: ["receive"]
            case let .local(format): ["local", "--format", format.rawValue, "--hz", "\(Settings.rate)", "--mode", Settings.isHDR ? "hdr" : "sdr"]
            }
        }
    }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private let powerItem = NSMenuItem(title: "", action: #selector(toggle), keyEquivalent: "g")
    private var remoteItem: NSMenuItem?
    private var rateMenu = NSMenuItem()
    private var colorMenu = NSMenuItem()
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var choiceItems: [NSMenuItem] = []
    private let followItem = NSMenuItem(title: "Start with Resolve", action: #selector(toggleFollow), keyEquivalent: "")
    private let pickItem = NSMenuItem(title: "Pick Clean Feed Automatically", action: #selector(togglePick), keyEquivalent: "")
    private let topItem = NSMenuItem(title: "Keep Window on Top", action: #selector(toggleTop), keyEquivalent: "")
    private let snapItem = NSMenuItem(title: "Snap to Screen Edges", action: #selector(toggleSnap), keyEquivalent: "")
    private var layoutMenu = NSMenuItem()
    private let rateItems = Settings.rates.map { NSMenuItem(title: $0.title, action: #selector(chooseRate), keyEquivalent: "") }
    private let colorItems = ["SDR (Rec.709)", "HDR (PQ, P3-D65)"].map { NSMenuItem(title: $0, action: #selector(chooseColor), keyEquivalent: "") }
    private let isLaptop = NSScreen.builtIn != nil
    private var child: Process?
    private var running: Choice?
    /// Starts as soon as the running child is gone.
    private var next: Choice?
    private var hotKey: EventHotKeyRef?

    /// Whether a menu bar instance runs, so `gradelink on` and `off` have someone to tell.
    nonisolated static func isRunning() -> Bool { InstanceLock.isTaken("menu") }

    nonisolated static func post(_ name: Notification.Name, object: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(name, object: object, userInfo: nil, deliverImmediately: true)
    }

    override init() {
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
        // Top level: only what is used every day.
        add("Vertical Window", .local(.vertical), symbol: "rectangle.portrait")
        add("Wide Window", .local(.wide), symbol: "rectangle")
        if isLaptop {
            remoteItem = add("Full Screen from Another Mac", .remote, symbol: "cable.connector")
        } else {
            add("Send to a MacBook…", #selector(sendToMacBook)).image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: nil)
        }
        menu.addItem(.separator())
        layoutMenu = submenu("Window Position", WindowLayout.menuItems(target: self, action: #selector(chooseLayout)))
        layoutMenu.image = NSImage(systemSymbolName: "rectangle.inset.topright.filled", accessibilityDescription: nil)
        menu.addItem(layoutMenu)
        powerItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        followItem.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil)
        powerItem.target = self
        powerItem.keyEquivalentModifierMask = [.control, .option, .command]
        menu.addItem(powerItem)
        followItem.toolTip = "Opens the window when Resolve starts and closes it when Resolve quits. Also switches on Open at Login."
        menu.addItem(.separator())
        let settings = submenu("Settings", settingsEntries())
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settings)
        let quit = NSMenuItem("Quit GradeLink", #selector(NSApplication.terminate), symbol: "xmark.rectangle", target: nil)
        quit.keyEquivalent = "q"
        menu.addItem(quit)
        item.menu = menu
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(remoteOn), name: Self.onNotification, object: nil)
        center.addObserver(self, selector: #selector(switchOff), name: Self.offNotification, object: nil)
        center.addObserver(self, selector: #selector(formatChanged), name: Settings.formatChanged, object: nil)
        registerHotKey()
        watchResolve()
        update()
    }

    private func settingsEntries() -> [NSMenuItem] {
        pickItem.toolTip = "Chooses Workspace > Video Clean Feed > GradeLink whenever Resolve starts. Needs Accessibility."
        for (entry, rate) in zip(rateItems, Settings.rates) { entry.tag = rate.hz }
        for (tag, entry) in colorItems.enumerated() { entry.tag = tag }
        rateMenu = submenu("", rateItems)
        colorMenu = submenu("", colorItems)
        let about = NSMenuItem(title: "GradeLink \(appVersion)", action: nil, keyEquivalent: "")
        about.isEnabled = false
        for (entry, symbol) in [(pickItem, "wand.and.stars"), (topItem, "pin"), (snapItem, "rectangle.dashed"), (loginItem, "person.crop.circle"),
                                (rateMenu, "film"), (colorMenu, "paintpalette")] {
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        snapItem.toolTip = "Let go of the window near an edge and it goes there. Hold Option to place it freely."
        return [followItem, pickItem, topItem, snapItem, loginItem, .separator(),
                rateMenu, colorMenu, .separator(),
                NSMenuItem("Show Log", #selector(showLog), symbol: "doc.text", target: self),
                NSMenuItem("Help", #selector(showHelp), symbol: "questionmark.circle", target: self), about]
    }

    private func submenu(_ title: String, _ entries: [NSMenuItem]) -> NSMenuItem {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for entry in entries {
            if entry.action != nil { entry.target = self }
            submenu.addItem(entry)
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    /// Also after the window was resized from tall to wide.
    @objc private func formatChanged(_ note: Notification) {
        guard case .local = running, let choice = (note.object as? String).flatMap(Choice.init(name:)), case let .local(format) = choice else { return }
        running = choice
        last = choice
        Settings.window = format
        update()
    }

    private func watchResolve() {
        let center = NSWorkspace.shared.notificationCenter
        for (name, started) in [(NSWorkspace.didLaunchApplicationNotification, true), (NSWorkspace.didTerminateApplicationNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, CleanFeedPicker.isResolve(app) else { return }
                MainActor.assumeIsolated { self?.resolve(started: started) }
            }
        }
    }

    /// Never touches the other Mac's picture.
    private func resolve(started: Bool) {
        guard Settings.followsResolve else { return }
        log(started ? "Resolve started" : "Resolve quit")
        if started {
            if child == nil { switchTo(.local(Settings.window)) }
        } else if case .local = running {
            switchOff()
        }
    }

    /// GradeLink opened at login, maybe after Resolve.
    func openedAtLogin() {
        if CleanFeedPicker.resolve != nil { resolve(started: true) }
    }

    @objc private func toggleFollow() {
        Settings.followsResolve.toggle()
        if Settings.followsResolve {
            // It can only notice Resolve while it runs.
            if SMAppService.mainApp.status != .enabled { toggleLogin() }
            if CleanFeedPicker.resolve != nil { resolve(started: true) }
        }
        update()
    }

    @objc private func togglePick() {
        Settings.picksFeed.toggle()
        if Settings.picksFeed {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }
        Settings.tellWindow()
        update()
    }

    @objc private func toggleTop() {
        Settings.staysOnTop.toggle()
        Settings.tellWindow()
        update()
    }

    @objc private func toggleSnap() {
        Settings.snaps.toggle()
        update()
    }

    @objc private func chooseLayout(_ entry: NSMenuItem) {
        guard let layout = entry.representedObject as? String else { return }
        Settings.tellWindow(Settings.layoutPrefix + layout)
    }

    @objc private func chooseRate(_ entry: NSMenuItem) {
        guard entry.tag != Settings.rate else { return }
        Settings.rate = entry.tag
        restartWindow()
    }

    @objc private func chooseColor(_ entry: NSMenuItem) {
        guard (entry.tag == 1) != Settings.isHDR else { return }
        Settings.isHDR = entry.tag == 1
        restartWindow()
    }

    /// The virtual display can't change while it exists.
    private func restartWindow() {
        if case .local = running, let running { switchTo(running) }
        update()
    }

    @objc private func showHelp() {
        if let url = URL(string: "https://github.com/smi-leonivkovic/gradelink#readme") { NSWorkspace.shared.open(url) }
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        menu.addItem(entry)
        return entry
    }

    @discardableResult
    private func add(_ title: String, _ choice: Choice, symbol: String) -> NSMenuItem {
        let entry = add(title, #selector(choose))
        entry.representedObject = choice.name
        entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        choiceItems.append(entry)
        return entry
    }

    /// What was on last. Nothing yet means a first start.
    private var last: Choice? {
        get {
            let defaults = UserDefaults.standard
            if let saved = defaults.string(forKey: "lastChoice").flatMap(Choice.init(name:)) { return saved }
            // 0.1 had only the other Mac's picture.
            return isLaptop && defaults.bool(forKey: "menuLoginItemOffered") ? .remote : nil
        }
        set { UserDefaults.standard.set(newValue?.name, forKey: "lastChoice") }
    }

    func openedByHand() {
        guard child == nil else { return }
        if let last { switchTo(last) } else { welcome() }
    }

    private func welcome() {
        let alert = NSAlert()
        alert.messageText = "Where does DaVinci Resolve run?"
        alert.informativeText = isLaptop
            ? "On this Mac, GradeLink shows Resolve's clean feed in a window. From another Mac, it fills this screen over a Thunderbolt cable."
            : "GradeLink can show Resolve's clean feed in a window here, or send it to a MacBook Pro over a Thunderbolt cable."
        alert.addButton(withTitle: isLaptop ? "On This Mac" : "Window on This Mac")
        alert.addButton(withTitle: isLaptop ? "On Another Mac" : "Send to a MacBook…")
        alert.addButton(withTitle: "Later")
        alert.window.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: switchTo(.local(.wide))
        case .alertSecondButtonReturn: if isLaptop { switchTo(.remote) } else { sendToMacBook() }
        default: break
        }
    }

    @objc private func choose(_ entry: NSMenuItem) {
        guard let choice = (entry.representedObject as? String).flatMap(Choice.init(name:)) else { return }
        if running == choice { switchOff() } else { switchTo(choice) }
    }

    /// ⌃⌥⌘G: off, or on with what was on last.
    @objc func toggle() {
        if child == nil { openedByHand() } else { switchOff() }
    }

    /// `gradelink on`, sent by the other Mac over SSH: always its picture. Opening the app again posts it too.
    @objc private func remoteOn(_ note: Notification) {
        if note.object as? String == "opened" { openedByHand() } else if running != .remote { switchTo(.remote) }
    }

    private func switchTo(_ choice: Choice) {
        last = choice
        if case let .local(format) = choice { Settings.window = format }
        guard child == nil else {
            // The window can do that itself, without closing.
            if case .local = running, case let .local(format) = choice, choice != running { return Settings.tellWindow(Settings.formatPrefix + format.rawValue) }
            next = choice
            terminateChild()
            return
        }
        launch(choice)
    }

    private func launch(_ choice: Choice) {
        guard let executable = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = executable
        process.arguments = choice.arguments
        // The child's own menu bar item would be a second icon.
        process.environment = ProcessInfo.processInfo.environment.merging(["GRADELINK_NO_STATUS_ITEM": "1"]) { $1 }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended() } }
        }
        do {
            try process.run()
            child = process
            running = choice
        } catch {
            log("Can't start \(choice.name): \(error)")
            showProblem(error)
        }
        update()
    }

    @objc func switchOff() {
        next = nil
        terminateChild()
    }

    /// SIGTERM: the child puts the display back before it quits. One that hangs is killed after 5 seconds.
    private func terminateChild() {
        guard let child else { return }
        child.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            guard child.isRunning else { return }
            log("The picture process hangs, killing it")
            kill(child.processIdentifier, SIGKILL)
        }
    }

    func stop() {
        next = nil
        guard let child else { return }
        child.terminate()
        let end = Date(timeIntervalSinceNow: 5)
        while child.isRunning, Date() < end { usleep(20000) }
        if child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }

    /// Also when the child quits by itself: window closed, Esc, or 3 seconds after the other Mac stopped sending.
    private func ended() {
        child = nil
        running = nil
        if let next {
            self.next = nil
            launch(next)
        }
        update()
    }

    @objc private func sendToMacBook() {
        guard let address = askForAddress(current: nil) else { return }
        UserDefaults.standard.set(address, forKey: "host")
        relaunch()
    }

    @objc private func showLog() { NSWorkspace.shared.open(logFile) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            log("Open at login: \(error)")
            showProblem(error)
        }
        update()
    }

    private func update() {
        for entry in choiceItems { entry.state = entry.representedObject as? String == running?.name ? .on : .off }
        powerItem.title = child == nil ? "Turn On" : "Turn Off"
        // Without a cable there is no other Mac to choose.
        let address = Receiver.thunderboltAddress
        remoteItem?.isHidden = address == nil && running != .remote
        remoteItem?.subtitle = address.map { "Address of this Mac: \($0)" } ?? "Waiting for the Thunderbolt cable"
        // The current value, readable without opening the submenu.
        rateMenu.title = "Frame Rate: " + (Settings.rates.first { $0.hz == Settings.rate }?.title.components(separatedBy: " (")[0] ?? "")
        colorMenu.title = "Color: " + (Settings.isHDR ? "HDR" : "SDR")
        followItem.state = Settings.followsResolve ? .on : .off
        pickItem.state = Settings.picksFeed ? .on : .off
        if case .local = running { layoutMenu.isEnabled = true } else { layoutMenu.isEnabled = false }
        snapItem.state = Settings.snaps ? .on : .off
        topItem.state = Settings.staysOnTop ? .on : .off
        for entry in rateItems { entry.state = entry.tag == Settings.rate ? .on : .off }
        for entry in colorItems { entry.state = (entry.tag == 1) == Settings.isHDR ? .on : .off }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        let on = child != nil
        item.button?.image = on ? MenuBarIcon.on : MenuBarIcon.off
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

extension MenuSwitch: NSMenuDelegate {
    /// The cable may have come or gone since.
    func menuNeedsUpdate(_: NSMenu) { update() }
}
