import Cocoa
import CVirtualDisplay
import GradeLinkCore
import IOKit.pwr_mgt
import Metal
import QuartzCore

/// Fullscreen output, or a resizable window for the window formats. Frames are copied into the drawable byte for byte, there is no shader in the path.
@MainActor
final class OutputWindow: NSObject {
    let layer = CAMetalLayer()
    private let window: KeyWindow
    private let overlay = CATextLayer()
    let chrome = WindowChrome()
    private var title = "GradeLink"
    private var originalMode: CGDisplayMode?
    private var defaultFrame: NSRect?
    private var displayID: CGDirectDisplayID?
    var statsVisible = false { didSet { overlay.isHidden = !statsVisible } }
    var isVisible: Bool { window.isVisible }
    private(set) var isWindowed = false
    private let closer = WindowCloser()

    init(device: MTLDevice) {
        window = KeyWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        layer.device = device
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.wantsExtendedDynamicRangeContent = true
        // The panel's native mode makes this 1:1. Nearest keeps a mistake visible instead of softly blurred.
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest

        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .black
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = .black
        view.layer?.addSublayer(layer)
        window.contentView = view

        overlay.fontSize = 13
        overlay.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        overlay.foregroundColor = CGColor(gray: 0.8, alpha: 1)
        overlay.backgroundColor = CGColor(gray: 0, alpha: 0.7)
        overlay.isHidden = true
        overlay.zPosition = 10
        view.layer?.addSublayer(overlay)

        // Over the Metal layer, which is a plain sublayer.
        chrome.frame = view.bounds
        chrome.autoresizingMask = [.width, .height]
        chrome.isHidden = true
        view.addSubview(chrome)
        chrome.layer?.zPosition = 20
        chrome.onHover = { [weak self] in self?.showWindowButtons($0) }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Stats", action: #selector(toggleStats), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Close GradeLink", action: #selector(NSApplication.terminate), keyEquivalent: "")
        chrome.menu = menu
    }

    func show(width: Int, height: Int, mode: ColorMode, referencePreset: Bool, windowed: Bool = false) async {
        if windowed { return showWindowed(width: width, height: height, mode: mode) }
        let wasWindowed = isWindowed
        if wasWindowed { leaveWindow() }
        let screen = NSScreen.forWindow
        guard let screen else { return }
        let id = screen.displayID
        displayID = id
        if referencePreset { usePreset(for: mode, on: id) } else { restorePreset() }
        if !window.isVisible || wasWindowed, let current = CGDisplayCopyDisplayMode(id), current.pixelWidth != width || current.width * 2 != width {
            // A scaled desktop resolution would resample the picture. macOS puts it back if the app dies.
            let native = displayModes(id).filter { $0.pixelWidth == width && $0.pixelHeight >= height && $0.width * 2 == width }
                .max { ($0.pixelHeight, $0.refreshRate) < ($1.pixelHeight, $1.refreshRate) }
            if let native, CGDisplaySetDisplayMode(id, native, nil) == .success {
                originalMode = current
                _ = await wait(upTo: 3) { NSScreen.with(id: id).map { Int($0.frame.width * $0.backingScaleFactor) == width } ?? false }
            }
        }
        let frame = (NSScreen.with(id: id) ?? screen).frame
        let scale = (NSScreen.with(id: id) ?? screen).backingScaleFactor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.setFrame(frame, display: true)
        layer.contentsScale = scale
        layer.drawableSize = CGSize(width: width, height: height)
        layer.pixelFormat = mode == .sdr ? .rgba16Float : .bgr10a2Unorm
        layer.colorspace = CGColorSpace(name: mode.colorSpaceName)
        let size = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
        // At the bottom, so a picture shorter than the panel starts below the notch.
        layer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        overlay.contentsScale = scale
        overlay.frame = CGRect(x: 20, y: 20, width: 480, height: 100)
        CATransaction.commit()
        if !window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            NSCursor.setHiddenUntilMouseMoves(true)
        }
        if !isPixelExact(width: width) { log("Warning: the panel is not at \(width) x \(height), the picture is being scaled") }
    }

    /// Fixed brightness and gamma while the picture is on. The user's own preset comes back in `hide`.
    private func usePreset(for mode: ColorMode, on id: CGDirectDisplayID) {
        guard let current = GLActiveDisplayPreset(id) else { return }
        let wanted = mode == .sdr ? "BT.1886" : "ST 2084"
        if current.contains(wanted) { return }
        if UserDefaults.standard.string(forKey: Self.presetKey) == nil { UserDefaults.standard.set(current, forKey: Self.presetKey) }
        if !GLSetDisplayPreset(id, wanted) { log("Could not switch the display preset to \(wanted)") }
    }

    /// Stored on disk, so it also comes back after a crash.
    private static let presetKey = "presetBeforeGradeLink"

    func restorePreset() {
        guard let saved = UserDefaults.standard.string(forKey: Self.presetKey) else { return }
        if let id = displayID ?? NSScreen.builtIn?.displayID, GLSetDisplayPreset(id, saved) { UserDefaults.standard.removeObject(forKey: Self.presetKey) }
    }

    func isPixelExact(width: Int) -> Bool {
        guard let id = displayID, let screen = NSScreen.with(id: id) else { return false }
        return Int(screen.frame.width * screen.backingScaleFactor) == width
    }

    /// Above 0 only while a reference mode is on.
    var isReferenceMode: Bool {
        displayID.flatMap(NSScreen.with(id:)).map { $0.maximumReferenceExtendedDynamicRangeColorComponentValue > 0 } ?? false
    }

    func setOverlay(_ text: String) { overlay.string = text }

    func setStatus(_ status: FeedStatus, hasPicture: Bool) {
        title = status.title
        if isWindowed { window.title = title }
        chrome.setStatus(status, hasPicture: hasPicture)
    }

    /// The menu bar item changed something.
    func applySettings(reset: Bool) {
        guard isWindowed else { return }
        window.level = Settings.staysOnTop ? .floating : .normal
        guard reset, let defaultFrame else { return }
        window.setFrame(defaultFrame, display: true, animate: true)
        window.saveFrame(usingName: closer.frameName)
        window.orderFrontRegardless()
    }

    @objc private func toggleStats(_ item: NSMenuItem) {
        statsVisible.toggle()
        item.state = statsVisible ? .on : .off
    }

    private func showWindowButtons(_ on: Bool) {
        guard isWindowed else { return }
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.18
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.animator().alphaValue = on ? 1 : 0 }
        }
    }

    /// A window next to other apps: the MacBook keeps its resolution and preset, the picture is scaled to the window.
    private func showWindowed(width: Int, height: Int, mode: ColorMode) {
        restorePreset()
        if let id = displayID, let originalMode { CGDisplaySetDisplayMode(id, originalMode, nil) }
        originalMode = nil
        let screen = NSScreen.forWindow
        guard let screen else { return }
        let aspect = NSSize(width: width, height: height)
        let reshape = !isWindowed || !window.isVisible || window.contentAspectRatio != aspect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reshape {
            // The picture fills the whole window. Its buttons fade in under the pointer.
            window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.takesKeyboard = false
            chrome.isHidden = false
            window.title = title
            window.level = Settings.staysOnTop ? .floating : .normal
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.delegate = closer
            window.contentAspectRatio = aspect
            window.contentMinSize = NSSize(width: aspect.width / aspect.height * 200, height: 200)
            // Three quarters of the screen height or half its width, at the right edge.
            let visible = screen.visibleFrame
            let factor = min(visible.height * 0.75 / aspect.height, visible.width * 0.5 / aspect.width)
            let size = NSSize(width: (aspect.width * factor).rounded(), height: (aspect.height * factor).rounded())
            let content = NSRect(x: visible.maxX - size.width - 24, y: visible.midY - size.height / 2, width: size.width, height: size.height)
            window.setFrame(window.frameRect(forContentRect: content), display: true)
            defaultFrame = window.frame
            // Back where it was last time, one place per format.
            closer.frameName = ""
            let name = "GradeLink picture \(width)x\(height)"
            window.setFrameUsingName(name)
            closer.frameName = name
        }
        layer.contentsScale = screen.backingScaleFactor
        layer.drawableSize = CGSize(width: width, height: height)
        layer.pixelFormat = mode == .sdr ? .rgba16Float : .bgr10a2Unorm
        layer.colorspace = CGColorSpace(name: mode.colorSpaceName)
        // Scaled anyway, so smooth instead of jagged.
        layer.magnificationFilter = .linear
        layer.minificationFilter = .linear
        layer.frame = window.contentView?.bounds ?? .zero
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        overlay.contentsScale = screen.backingScaleFactor
        overlay.frame = CGRect(x: 10, y: 10, width: 400, height: 90)
        CATransaction.commit()
        // A saved frame that had to move onto a smaller screen may have another shape.
        layer.contentsGravity = .resizeAspect
        isWindowed = true
        if !window.isVisible {
            showWindowButtons(false)
            // Without activating: Resolve hides its feed when another app comes to the front.
            window.orderFrontRegardless()
        }
    }

    /// Back to the borderless full-screen window. `show` then sets size, mode and frame.
    private func leaveWindow() {
        window.delegate = nil
        window.styleMask = [.borderless, .nonactivatingPanel]
        window.isMovableByWindowBackground = false
        window.takesKeyboard = true
        chrome.isHidden = true
        layer.contentsGravity = .resize
        window.level = .screenSaver
        window.contentAspectRatio = .zero
        window.contentMinSize = .zero
        layer.autoresizingMask = []
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest
        isWindowed = false
    }

    func hide() {
        window.orderOut(nil)
        restorePreset()
        if let id = displayID, let originalMode { CGDisplaySetDisplayMode(id, originalMode, nil) }
        originalMode = nil
    }
}

final class Receiver: @unchecked Sendable {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let output: OutputWindow
    private let layer: CAMetalLayer
    private let lock = NSLock()
    private var pool: [MTLBuffer] = []
    private let inFlight = DispatchSemaphore(value: 3)
    private var clock = ClockSync()
    private var frames = 0
    private var bytes = 0
    private var latencySum = 0.0
    private var latencyCount = 0
    private var gaps = 0
    private var format: (width: Int, height: Int, mode: ColorMode, reference: Bool, windowed: Bool)?
    private var statsTimer: Timer?
    private var statusItem: NSStatusItem?
    private let statusLine = NSMenuItem(title: "Waiting for the Studio on the Thunderbolt cable", action: nil, keyEquivalent: "")
    private var sleepAssertion: IOPMAssertionID = 0
    @MainActor private let picker = CleanFeedPicker()
    @MainActor private var autoPicked = false
    private let link: Link

    @MainActor
    init(link: Link = .thunderbolt) throws {
        self.link = link
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw LinkError("No Metal device") }
        self.device = device
        self.queue = queue
        output = OutputWindow(device: device)
        layer = output.layer
    }

    @MainActor
    func stop() { output.hide() }

    @MainActor
    func setStatus(_ status: FeedStatus, hasPicture: Bool) {
        output.setStatus(status, hasPicture: hasPicture)
        switch status {
        case .resolveClosed: autoPicked = false
        case .live: autoPicked = true
        // Once per start of Resolve: whoever switches the feed off there wants it off.
        case .notPicked where Settings.picksFeed && !autoPicked:
            autoPicked = true
            picker.pickQuietly()
        default: break
        }
    }

    /// The window gets a button that picks GradeLink as clean feed in Resolve.
    @MainActor
    func offerPicker() {
        DistributedNotificationCenter.default().addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] note in
            let reset = note.object as? String == Settings.resetWindow
            MainActor.assumeIsolated {
                self?.output.applySettings(reset: reset)
                if !Settings.picksFeed { self?.picker.cancel() }
            }
        }
        output.chrome.onPick = { [output, picker] in picker.pick { output.chrome.setNote($0) } }
        output.chrome.onResume = { CleanFeedPicker.bringResolveToFront() }
    }

    /// For the menu: what to enter on the other Mac.
    static var thunderboltAddress: String? {
        guard var address = ThunderboltBridge.address() else { return nil }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return String(cString: text)
    }

    @MainActor
    func start() {
        output.restorePreset()
        let menu = NSMenu()
        menu.autoenablesItems = false
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(NSMenuItem(title: "Quit GradeLink", action: #selector(NSApplication.terminate), keyEquivalent: "q"))
        // Started by the menu bar switch, which has its own icon.
        if ProcessInfo.processInfo.environment["GRADELINK_NO_STATUS_ITEM"] == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = MenuBarIcon.on
            item.menu = menu
            statusItem = item
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [output] event in
            // Esc leaves the full screen. A window has a close button, and Esc is hit too easily while working next to it.
            if event.keyCode == 53, !output.isWindowed { NSApp.terminate(nil); return nil }
            if event.modifierFlags.contains(.command) {
                guard ["w", "q"].contains(event.charactersIgnoringModifiers) else { return event }
                NSApp.terminate(nil)
                return nil
            }
            if event.charactersIgnoringModifiers == "s" { output.statsVisible.toggle(); return nil }
            return event
        }
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOverlay() }
        }
        Thread { [self] in listenLoop() }.start()
    }

    @MainActor
    private func updateOverlay() {
        let line: String? = lock.withLock {
            defer { frames = 0; bytes = 0; latencySum = 0; latencyCount = 0 }
            guard let format else { return nil }
            let latency = latencyCount > 0 ? String(format: "%.0f ms", latencySum / Double(latencyCount) * 1000) : "–"
            return String(format: "%@  %d x %d\n%d fps  %.1f Gbit/s  latency %@\nmissed frames %d", format.mode.name, format.width, format.height, frames, Double(bytes) * 8 / 1e9, latency, gaps)
        }
        guard let line, output.isVisible else { return }
        let width = lock.withLock { format?.width ?? 0 }
        let scaling = output.isWindowed ? "window, scaled" : output.isPixelExact(width: width) ? "1:1 pixels" : "SCALED"
        output.setOverlay(line + "\n" + scaling + (output.isReferenceMode ? ", reference mode" : ", brightness from the MacBook's own setting"))
    }

    private func listenLoop() {
        var lastError = ""
        while true {
            do {
                let listener = try Listener(on: link)
                log(link.interface == Link.loopback.interface ? "Waiting for the capture on this Mac" : "Waiting for the Studio on the Thunderbolt Bridge")
                lastError = ""
                while true {
                    let connection = try listener.accept()
                    do { try receive(connection) } catch {
                        // The Studio looks every 1.5 s whether this app is open. That's no stream.
                        if lock.withLock({ format != nil }) { log("\(error)") }
                    }
                    connection.cancel()
                    ended()
                }
            } catch {
                if "\(error)" != lastError { log("\(error). Retrying every second.") }
                lastError = "\(error)"
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private func receive(_ connection: Connection) throws {
        lock.withLock { clock = ClockSync(); gaps = 0 }
        // On one Mac the playback in Resolve keeps the screen awake. A forgotten window must not.
        if link.interface != Link.loopback.interface { IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "GradeLink is showing the Studio's picture" as CFString, &sleepAssertion) }
        let pings = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        pings.schedule(deadline: .now(), repeating: 0.25)
        pings.setEventHandler {
            var ping = Header(type: .ping)
            ping.time = CACurrentMediaTime()
            try? connection.send(ping)
        }
        pings.resume()
        defer { pings.cancel() }

        var lastSeq: UInt64 = 0
        while true {
            let header = try connection.readHeader()
            switch header.type {
            case .pong:
                lock.withLock { clock.add(pingSent: header.time, remote: header.time2, pongReceived: CACurrentMediaTime()) }
            case .frame:
                let size = Int(header.payloadSize)
                inFlight.wait()
                do {
                    let buffer = try takeBuffer(size)
                    try connection.read(into: UnsafeMutableRawBufferPointer(start: buffer.contents(), count: size))
                    if lastSeq != 0, header.seq != lastSeq + 1 { lock.withLock { gaps += 1 } }
                    lastSeq = header.seq
                    prepareOutput(header)
                    present(buffer, header, connection)
                } catch {
                    inFlight.signal()
                    throw error
                }
            case .ping, .presented, .readback:
                throw LinkError("Unexpected message")
            }
        }
    }

    private func takeBuffer(_ size: Int) throws -> MTLBuffer {
        if let buffer = lock.withLock({ () -> MTLBuffer? in
            pool.removeAll { $0.length != size }
            return pool.popLast()
        }) { return buffer }
        guard let buffer = device.makeBuffer(length: size, options: .storageModeShared) else { throw LinkError("Out of memory") }
        return buffer
    }

    private func prepareOutput(_ header: Header) {
        let new = (width: Int(header.width), height: Int(header.height), mode: header.mode, reference: header.referencePreset && !header.windowed,
                   windowed: header.windowed)
        if let format = lock.withLock({ format }), format == new { return }
        let ready = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await output.show(width: new.width, height: new.height, mode: new.mode, referencePreset: new.reference, windowed: new.windowed)
            ready.signal()
        }
        ready.wait()
        if lock.withLock({ format == nil }) { log(link.interface == Link.loopback.interface ? "Showing the picture" : "Showing the Studio's picture") }
        lock.withLock { format = new }
    }

    private func finish(_ buffer: MTLBuffer) {
        lock.withLock { pool.append(buffer) }
        inFlight.signal()
    }

    private func present(_ buffer: MTLBuffer, _ header: Header, _ connection: Connection) {
        autoreleasepool {
            let width = Int(header.width), height = Int(header.height), bytesPerRow = Int(header.bytesPerRow)
            guard let drawable = layer.nextDrawable(), drawable.texture.width == width, drawable.texture.height == height,
                  let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else {
                lock.withLock { gaps += 1 }
                finish(buffer)
                return
            }
            let size = MTLSize(width: width, height: height, depth: 1)
            blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: bytesPerRow, sourceBytesPerImage: bytesPerRow * height, sourceSize: size,
                      to: drawable.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            var copy: MTLBuffer?
            if header.wantsReadback, let target = device.makeBuffer(length: bytesPerRow * height, options: .storageModeShared) {
                blit.copy(from: drawable.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: size,
                          to: target, destinationOffset: 0, destinationBytesPerRow: bytesPerRow, destinationBytesPerImage: bytesPerRow * height)
                copy = target
            }
            blit.endEncoding()
            drawable.addPresentedHandler { [weak self] shown in
                guard let self, shown.presentedTime > 0 else { return }
                let latency: Double? = self.lock.withLock {
                    guard let offset = self.clock.offset else { return nil }
                    let value = shown.presentedTime + offset - header.time
                    self.latencySum += value
                    self.latencyCount += 1
                    return value
                }
                guard let latency else { return }
                var message = Header(type: .presented)
                message.seq = header.seq
                message.time = latency
                try? connection.send(message)
            }
            commands.addCompletedHandler { [weak self] _ in
                self?.finish(buffer)
                guard let copy else { return }
                var message = header
                message.type = .readback
                DispatchQueue.global().async {
                    try? connection.send(message, payload: UnsafeRawBufferPointer(start: copy.contents(), count: copy.length))
                }
            }
            commands.present(drawable)
            commands.commit()
            lock.withLock {
                frames += 1
                bytes += Int(header.payloadSize)
            }
        }
    }

    /// Gives a dropped connection 3 seconds to come back. Then the app quits, which puts the MacBook's
    /// own desktop back, and opening it again starts the next stream.
    private func ended() {
        if sleepAssertion != 0 { IOPMAssertionRelease(sleepAssertion) }
        sleepAssertion = 0
        guard lock.withLock({ defer { format = nil }; return format != nil }) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if lock.withLock({ format == nil }) { NSApp.terminate(nil) }
        }
    }
}

/// Closing the picture window quits the receiver, which hands the MacBook back as it was.
final class WindowCloser: NSObject, NSWindowDelegate {
    var frameName = ""

    func windowWillClose(_: Notification) {
        log("Window closed")
        NSApp.terminate(nil)
    }

    func windowDidMove(_ note: Notification) { save(note) }
    func windowDidEndLiveResize(_ note: Notification) { save(note) }

    private func save(_ note: Notification) {
        guard !frameName.isEmpty else { return }
        (note.object as? NSWindow)?.saveFrame(usingName: frameName)
    }
}
