import Cocoa
import GradeLinkCore
import ServiceManagement

/// Menu bar item on the Studio. Waits for the MacBook, asks, and runs the stream.
@MainActor
final class SenderMenu: NSObject {
    private let makeSender: (ColorMode, StreamFormat) -> Sender
    private let host: String
    private var mode: ColorMode
    private var sender: Sender?
    private var present = false
    /// Set by Stop: an app still open on the MacBook must not start the stream again right away.
    private var waitsForReceiverToClose = false
    private var hasConnected = false
    private var disconnectedSince: Double?
    private var starting = false
    private var problem: String?
    private var prompt: NSAlert?
    private var watcher: LinkWatcher?
    private var picker: CleanFeedPicker?
    private var pattern: PatternWindow?
    private var timer: Timer?
    private var lastUpdate = CACurrentMediaTime()

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let status = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Use MacBook as grading monitor", action: #selector(toggle), keyEquivalent: "")
    private let sdr = NSMenuItem(title: "SDR (Rec.709)", action: #selector(useSDR), keyEquivalent: "")
    private let hdr = NSMenuItem(title: "HDR (PQ, P3-D65)", action: #selector(useHDR), keyEquivalent: "")
    private let referenceItem = NSMenuItem(title: "SDR reference brightness (100 nits)", action: #selector(toggleReference), keyEquivalent: "")
    private let patternItem = NSMenuItem(title: "Test pattern", action: #selector(togglePattern), keyEquivalent: "")
    private let remoteItem = NSMenuItem(title: "Restart on the MacBook", action: #selector(startRemote), keyEquivalent: "")
    private let pickItem = NSMenuItem(title: "Pick Clean Feed Automatically", action: #selector(togglePick), keyEquivalent: "")
    private let addressItem = NSMenuItem(title: "MacBook Address…", action: #selector(changeAddress), keyEquivalent: "")
    private let logItem = NSMenuItem(title: "Show Log", action: #selector(showLog), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")

    /// `startNow` skips the question (command line `send`).
    private let formatItems = StreamFormat.allCases.map { NSMenuItem(title: $0.title, action: #selector(chooseFormat), keyEquivalent: "") }

    init(host: String, mode: ColorMode, startNow: Bool, makeSender: @escaping (ColorMode, StreamFormat) -> Sender) {
        self.host = host
        self.mode = mode
        self.makeSender = makeSender
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        for (entry, format) in zip(formatItems, StreamFormat.allCases) { entry.representedObject = format.rawValue }
        for entry in [status, toggleItem, .separator(), sdr, hdr, referenceItem, .separator()] + formatItems
            + [.separator(), patternItem, remoteItem, .separator(), pickItem, addressItem, loginItem, logItem] {
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(NSMenuItem(title: "Quit GradeLink", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        item.menu = menu
        // .common, so it keeps counting while the menu is open
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if startNow { start() }
        let watcher = LinkWatcher(host: host, onChange: { [weak self] in self?.linkChanged($0) }, onReceiver: { [weak self] in self?.receiverSeen($0) })
        watcher.setLooksForReceiver(!startNow)
        watcher.start()
        self.watcher = watcher
        update()
    }

    private func linkChanged(_ isPresent: Bool) {
        log(isPresent ? "MacBook connected" : "MacBook disconnected")
        present = isPresent
        if isPresent {
            if sender == nil, !starting { ask() }
        } else {
            if prompt != nil { NSApp.abortModal() }
            stop()
        }
        update()
    }

    /// GradeLink was opened on the MacBook: that is the yes, no question needed.
    private func receiverSeen(_ isOpen: Bool) {
        guard sender == nil, !starting else { return }
        guard isOpen else {
            waitsForReceiverToClose = false
            return
        }
        guard !waitsForReceiverToClose, problem == nil else { return }
        if prompt != nil { NSApp.abortModal() }
        start()
    }

    /// Esc on the MacBook closes the app there. Then the display here has no use either.
    private func stopIfReceiverLeft() {
        guard let sender else { return }
        if sender.isConnected {
            hasConnected = true
            disconnectedSince = nil
            return
        }
        guard hasConnected else { return }
        let since = disconnectedSince ?? CACurrentMediaTime()
        disconnectedSince = since
        if CACurrentMediaTime() - since > 5 { stop() }
    }

    private func ask() {
        let alert = NSAlert()
        alert.messageText = "Use the MacBook as a grading monitor?"
        alert.informativeText = "Its screen switches to the picture from this Mac. Everything goes back when you stop or unplug it."
        alert.addButton(withTitle: "Use as Monitor")
        alert.addButton(withTitle: "Not Now")
        alert.window.level = .floating
        prompt = alert
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        alert.window.orderOut(nil)
        prompt = nil
        if answer == .alertFirstButtonReturn { start() }
    }

    private func start() {
        guard sender == nil, !starting else { return }
        starting = true
        problem = nil
        hasConnected = false
        disconnectedSince = nil
        watcher?.setLooksForReceiver(false)
        let new = makeSender(mode, format)
        new.setReferencePreset(wantsReference)
        // A new display is a new chance, also when the feed was on before.
        let picker = CleanFeedPicker()
        self.picker = picker
        new.onStatus = { status, _ in picker.follow(status) }
        new.onUserStop = { [weak self] in self?.stop(); self?.update() }
        Task {
            do {
                try await new.start()
                sender = new
            } catch {
                new.stop()
                problem = "\(error)"
                watcher?.setLooksForReceiver(true)
                log("\(error)")
                starting = false
                update()
                if error is ScreenRecordingMissing { showProblem(error) }
            }
            starting = false
            update()
        }
    }

    private func stop() {
        pattern?.close()
        pattern = nil
        picker?.cancel()
        guard let old = sender else { return }
        old.stop()
        sender = nil
        waitsForReceiverToClose = true
        watcher?.setLooksForReceiver(true)
    }

    private func update() {
        stopIfReceiverLeft()
        let now = CACurrentMediaTime(), elapsed = max(now - lastUpdate, 0.001)
        lastUpdate = now
        let connected = sender?.isConnected ?? false
        item.button?.image = connected ? MenuBarIcon.on : MenuBarIcon.off
        toggleItem.title = sender == nil ? "Use MacBook as grading monitor" : "Stop"
        toggleItem.isEnabled = !starting && (sender != nil || present)
        for entry in formatItems { entry.state = entry.representedObject as? String == format.rawValue ? .on : .off }
        sdr.state = mode == .sdr ? .on : .off
        hdr.state = mode == .hdr ? .on : .off
        patternItem.state = pattern == nil ? .off : .on
        patternItem.isEnabled = sender != nil
        referenceItem.state = reference ? .on : .off
        // A window shares the panel with other apps, so it never switches the MacBook's preset.
        referenceItem.isEnabled = mode == .sdr && !format.isWindowed
        remoteItem.isEnabled = sender?.sshTarget != nil
        pickItem.state = Settings.picksFeed ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        guard let sender else {
            status.title = starting ? "Starting" : problem ?? (present ? "MacBook connected" : "Waiting for the MacBook on the Thunderbolt cable")
            return
        }
        let s = sender.takeStats()
        guard connected else {
            status.title = "Waiting for GradeLink on the MacBook"
            return
        }
        let latency = s.latencies.isEmpty ? "" : String(format: ", %.0f ms", s.latencies.reduce(0, +) / Double(s.latencies.count) * 1000)
        status.title = String(format: "%.0f fps, %.1f Gbit/s%@", Double(s.sent) / elapsed, Double(s.bytes) * 8 / elapsed / 1e9, latency)
    }

    @objc private func toggle() {
        if sender == nil { start() } else { stop() }
        update()
    }

    @objc private func startRemote() {
        if let sender, let target = sender.sshTarget { sender.startRemote(target) }
    }

    @objc private func togglePick() {
        Settings.picksFeed.toggle()
        if Settings.picksFeed { CleanFeedPicker.askForPermission() }
        picker?.settingChanged()
        update()
    }

    @objc private func showLog() { NSWorkspace.shared.open(logFile) }

    @objc private func changeAddress() {
        guard let new = askForAddress(current: host), new != host else { return }
        UserDefaults.standard.set(new, forKey: "host")
        // It belonged to the old address.
        UserDefaults.standard.removeObject(forKey: "ssh")
        relaunch()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { log("Open at login: \(error)") }
        update()
    }

    private var reference: Bool { UserDefaults.standard.bool(forKey: "sdrReference") }
    /// PQ is absolute, so HDR always needs its reference mode. For SDR it's a choice.
    private var wantsReference: Bool { !format.isWindowed && (mode == .hdr || reference) }

    @objc private func toggleReference() {
        UserDefaults.standard.set(!reference, forKey: "sdrReference")
        sender?.setReferencePreset(wantsReference)
        update()
    }

    private var format: StreamFormat {
        UserDefaults.standard.string(forKey: "format").flatMap(StreamFormat.init(rawValue:)) ?? .panel
    }

    /// The virtual display can't change size, so a running stream starts again with a new one.
    @objc private func chooseFormat(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, raw != format.rawValue else { return }
        UserDefaults.standard.set(raw, forKey: "format")
        if self.sender != nil {
            stop()
            waitsForReceiverToClose = false
            start()
        }
        update()
    }

    @objc private func useSDR() { change(to: .sdr) }
    @objc private func useHDR() { change(to: .hdr) }

    private func change(to new: ColorMode) {
        mode = new
        guard let sender else { return update() }
        sender.setReferencePreset(wantsReference)
        Task {
            do { try await sender.setMode(new) } catch { log("Mode change failed: \(error)") }
            if pattern != nil { togglePattern(); togglePattern() }
            update()
        }
    }

    @objc private func togglePattern() {
        if let pattern {
            pattern.close()
            self.pattern = nil
            sender?.feed.setBypassed(false)
        } else if let sender, let screen = NSScreen.with(id: sender.displayID) {
            sender.feed.setBypassed(true)
            do { pattern = try PatternWindow(screen: screen, mode: sender.mode) } catch { log("\(error)") }
        }
        update()
    }
}
