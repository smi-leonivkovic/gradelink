import Cocoa
import GradeLinkCore
import ServiceManagement

/// Menu bar item on the Studio. Waits for the MacBook, asks, and runs the stream.
@MainActor
final class SenderMenu: NSObject {
    private let makeSender: (ColorMode) -> Sender
    private let host: String
    private var mode: ColorMode
    private var sender: Sender?
    private var present = false
    private var starting = false
    private var problem: String?
    private var prompt: NSAlert?
    private var watcher: LinkWatcher?
    private var pattern: PatternWindow?
    private var timer: Timer?
    private var lastUpdate = CACurrentMediaTime()

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let status = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
    private let toggleItem = NSMenuItem(title: "Use MacBook as grading monitor", action: #selector(toggle), keyEquivalent: "")
    private let sdr = NSMenuItem(title: "SDR (Rec.709)", action: #selector(useSDR), keyEquivalent: "")
    private let hdr = NSMenuItem(title: "HDR (PQ, P3-D65)", action: #selector(useHDR), keyEquivalent: "")
    private let patternItem = NSMenuItem(title: "Test pattern", action: #selector(togglePattern), keyEquivalent: "")
    private let remoteItem = NSMenuItem(title: "Restart on the MacBook", action: #selector(startRemote), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")

    /// `startNow` skips the question (command line `send`).
    init(host: String, mode: ColorMode, startNow: Bool, makeSender: @escaping (ColorMode) -> Sender) {
        self.host = host
        self.mode = mode
        self.makeSender = makeSender
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        for entry in [status, toggleItem, .separator(), sdr, hdr, .separator(), patternItem, remoteItem, .separator(), loginItem] {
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
        let watcher = LinkWatcher(host: host) { [weak self] in self?.linkChanged($0) }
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
        let new = makeSender(mode)
        Task {
            do {
                try await new.start()
                sender = new
            } catch {
                new.stop()
                problem = "\(error)"
                log("\(error)")
            }
            starting = false
            update()
        }
    }

    private func stop() {
        pattern?.close()
        pattern = nil
        sender?.stop()
        sender = nil
    }

    private func update() {
        let now = CACurrentMediaTime(), elapsed = max(now - lastUpdate, 0.001)
        lastUpdate = now
        let connected = sender?.isConnected ?? false
        item.button?.image = NSImage(systemSymbolName: connected ? "display.2" : "display", accessibilityDescription: "GradeLink")
        item.button?.appearsDisabled = !connected
        toggleItem.title = sender == nil ? "Use MacBook as grading monitor" : "Stop"
        toggleItem.isEnabled = !starting && (sender != nil || present)
        sdr.state = mode == .sdr ? .on : .off
        hdr.state = mode == .hdr ? .on : .off
        patternItem.state = pattern == nil ? .off : .on
        patternItem.isEnabled = sender != nil
        remoteItem.isEnabled = sender?.sshTarget != nil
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

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { log("Open at login: \(error)") }
        update()
    }

    @objc private func useSDR() { change(to: .sdr) }
    @objc private func useHDR() { change(to: .hdr) }

    private func change(to new: ColorMode) {
        mode = new
        guard let sender else { return update() }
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
        } else if let sender, let screen = NSScreen.with(id: sender.displayID) {
            do { pattern = try PatternWindow(screen: screen, mode: sender.mode) } catch { log("\(error)") }
        }
        update()
    }
}
