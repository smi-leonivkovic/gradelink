import Cocoa
import GradeLinkCore

/// Menu bar item on the Studio.
@MainActor
final class SenderMenu: NSObject {
    private let sender: Sender
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let status = NSMenuItem(title: "Starting", action: nil, keyEquivalent: "")
    private let sdr = NSMenuItem(title: "SDR (Rec.709)", action: #selector(useSDR), keyEquivalent: "")
    private let hdr = NSMenuItem(title: "HDR (PQ, P3-D65)", action: #selector(useHDR), keyEquivalent: "")
    private let patternItem = NSMenuItem(title: "Test pattern", action: #selector(togglePattern), keyEquivalent: "")
    private let remoteItem = NSMenuItem(title: "Start on the MacBook", action: #selector(startRemote), keyEquivalent: "")
    private var pattern: PatternWindow?
    private var timer: Timer?
    private var lastUpdate = CACurrentMediaTime()

    init(sender: Sender) {
        self.sender = sender
        super.init()
        let menu = NSMenu()
        menu.autoenablesItems = false
        status.isEnabled = false
        for entry in [status, .separator(), sdr, hdr, .separator(), patternItem, remoteItem, .separator()] {
            entry.target = self
            menu.addItem(entry)
        }
        menu.addItem(NSMenuItem(title: "Quit GradeLink", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        item.menu = menu
        // .common, so it keeps counting while the menu is open
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        remoteItem.isHidden = sender.sshTarget == nil
        update()
    }

    private func update() {
        let now = CACurrentMediaTime(), elapsed = max(now - lastUpdate, 0.001)
        lastUpdate = now
        let s = sender.takeStats()
        let connected = sender.isConnected
        item.button?.image = NSImage(systemSymbolName: connected ? "display.2" : "display.trianglebadge.exclamationmark", accessibilityDescription: "GradeLink")
        sdr.state = sender.mode == .sdr ? .on : .off
        hdr.state = sender.mode == .hdr ? .on : .off
        patternItem.state = pattern == nil ? .off : .on
        guard connected else {
            status.title = "Waiting for the MacBook at \(sender.host)"
            return
        }
        let latency = s.latencies.isEmpty ? "" : String(format: ", %.0f ms", s.latencies.reduce(0, +) / Double(s.latencies.count) * 1000)
        status.title = String(format: "%.0f fps, %.1f Gbit/s%@", Double(s.sent) / elapsed, Double(s.bytes) * 8 / elapsed / 1e9, latency)
    }

    @objc private func startRemote() { if let target = sender.sshTarget { sender.startRemote(target) } }

    @objc private func useSDR() { change(to: .sdr) }
    @objc private func useHDR() { change(to: .hdr) }

    private func change(to mode: ColorMode) {
        Task {
            do { try await sender.setMode(mode) } catch { log("Mode change failed: \(error)") }
            if pattern != nil { togglePattern(); togglePattern() }
            update()
        }
    }

    @objc private func togglePattern() {
        if let pattern {
            pattern.close()
            self.pattern = nil
        } else if let screen = NSScreen.with(id: sender.displayID) {
            do { pattern = try PatternWindow(screen: screen, mode: sender.mode) } catch { log("\(error)") }
        }
        update()
    }
}
