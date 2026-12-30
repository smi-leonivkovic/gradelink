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
    private var aspect = NSSize.zero
    /// The last frame set from here. Any other one came from outside, for example from Rectangle.
    private var ownFrame = NSRect.zero
    /// Where the window stays when a resize changes the format.
    private var resizedFrame: NSRect?
    /// Asks for another format, on one Mac only.
    var onFormat: ((StreamFormat) -> Void)?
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
        closer.onDrop = { [weak self] in self?.snap() }
        closer.onResize = { [weak self] in self?.reshaped(byHand: $0) }
        let menu = NSMenu()
        for entry in WindowLayout.menuItems(target: self, action: #selector(chooseLayout)) { menu.addItem(entry) }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem("Show Stats", #selector(toggleStats), symbol: "gauge.with.dots.needle.50percent", target: self))
        menu.addItem(NSMenuItem("Close Window", #selector(NSApplication.terminate), symbol: "xmark", target: nil))
        chrome.menu = menu
    }

    func show(width: Int, height: Int, mode: ColorMode, referencePreset: Bool, windowed: Bool = false, shape: (width: Int, height: Int)? = nil) async {
        if windowed { return showWindowed(width: width, height: height, shape: shape ?? (width, height), mode: mode) }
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
    func applySettings() {
        if isWindowed { window.level = Settings.staysOnTop ? .floating : .normal }
    }

    func apply(_ layout: WindowLayout) {
        guard isWindowed, let area = area else { return }
        glide(to: layout.frame(aspect: aspect, in: area))
        window.orderFrontRegardless()
    }

    @objc private func chooseLayout(_ item: NSMenuItem) {
        if let layout = (item.representedObject as? String).flatMap(WindowLayout.init(rawValue:)) { apply(layout) }
    }

    /// The screen the window is on, without menu bar and Dock.
    private var area: NSRect? {
        let screen = window.screen.flatMap { CGDisplayVendorNumber($0.displayID) == 0x474C ? nil : $0 } ?? NSScreen.forWindow
        return screen?.visibleFrame
    }

    private func snap() {
        guard isWindowed, Settings.snaps, !NSEvent.modifierFlags.contains(.option), let area else { return }
        let target = WindowLayout.snapped(window.frame, in: area)
        if target != window.frame { glide(to: target) }
    }

    /// By hand the window ends up as large as the picture. A window manager's frame stays as it is, with black around the picture.
    private func reshaped(byHand: Bool) {
        guard isWindowed, byHand || window.frame != ownFrame else { return }
        let current = StreamFormat.fitting(width: aspect.width, height: aspect.height)
        let wanted = onFormat == nil ? current : .fitting(width: window.frame.width, height: window.frame.height)
        let size = wanted.size()
        var frame = window.frame
        if byHand {
            frame = WindowLayout.trimmed(frame, to: CGSize(width: size.width, height: size.height))
            if Settings.snaps, !NSEvent.modifierFlags.contains(.option), let area {
                frame = WindowLayout.snapped(WindowLayout.filled(frame, in: area), in: area)
            }
        }
        if byHand, frame != window.frame { glide(to: frame) }
        ownFrame = frame
        guard wanted != current else { return }
        resizedFrame = frame
        onFormat?(wanted)
    }

    private func glide(to frame: NSRect) {
        ownFrame = frame
        NSAnimationContext.runAnimationGroup {
            $0.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.22
            $0.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrame(frame, display: true)
        }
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
    /// `shape`: the format, which gives the window its form and its remembered place. The picture can have fewer pixels.
    private func showWindowed(width: Int, height: Int, shape: (width: Int, height: Int), mode: ColorMode) {
        restorePreset()
        if let id = displayID, let originalMode { CGDisplaySetDisplayMode(id, originalMode, nil) }
        originalMode = nil
        let screen = NSScreen.forWindow
        guard let screen else { return }
        let new = NSSize(width: shape.width, height: shape.height)
        let reshape = !isWindowed || !window.isVisible || aspect != new
        aspect = new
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
            // Any shape while resizing. `reshaped` then picks the format that fits.
            window.contentMinSize = NSSize(width: 160, height: 160)
            // Before the first new frame, or that would be saved for the old format.
            closer.frameName = ""
            // Three quarters of the screen height or half its width, at the right edge.
            let visible = screen.visibleFrame
            let factor = min(visible.height * 0.75 / aspect.height, visible.width * 0.5 / aspect.width)
            let size = NSSize(width: (aspect.width * factor).rounded(), height: (aspect.height * factor).rounded())
            let content = NSRect(x: visible.maxX - size.width - 24, y: visible.midY - size.height / 2, width: size.width, height: size.height)
            window.setFrame(window.frameRect(forContentRect: content), display: true)
            // Back where it was last time, one place per format.
            let name = "GradeLink picture \(shape.width)x\(shape.height)"
            if let resizedFrame { window.setFrame(resizedFrame, display: true) } else {
                let first = window.frame
                window.setFrameUsingName(name)
                // A tall place for a wide picture helps nobody.
                if StreamFormat.fitting(width: window.frame.width, height: window.frame.height) != .fitting(width: new.width, height: new.height) { window.setFrame(first, display: true) }
            }
            resizedFrame = nil
            ownFrame = window.frame
            closer.frameName = name
            window.saveFrame(usingName: name)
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
        aspect = .zero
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
    private var cropFormat: StreamFormat?
    private var cropFeed = CGRect.zero
    private var shownFormat: StreamFormat?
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
    func offerPicker(onFormat: @escaping (StreamFormat) -> Void) {
        output.onFormat = onFormat
        DistributedNotificationCenter.default().addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] note in
            let what = note.object as? String ?? ""
            let layout = what.hasPrefix(Settings.layoutPrefix) ? WindowLayout(rawValue: String(what.dropFirst(Settings.layoutPrefix.count))) : nil
            MainActor.assumeIsolated {
                self?.output.applySettings()
                if let layout { self?.output.apply(layout) }
                if what.hasPrefix(Settings.formatPrefix), let format = StreamFormat(rawValue: String(what.dropFirst(Settings.formatPrefix.count))) {
                    self?.output.onFormat?(format)
                }
                if !Settings.picksFeed { self?.picker.cancel() }
            }
        }
        output.chrome.onPick = { [output, picker] in picker.pick { output.chrome.setNote($0) } }
        output.chrome.onResume = { CleanFeedPicker.bringResolveToFront() }
    }

    /// Shows only the middle of the picture, in this format.
    func crop(to format: StreamFormat? = nil, of feed: CGRect? = nil) {
        lock.withLock {
            cropFormat = format ?? cropFormat
            cropFeed = feed ?? cropFeed
        }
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
                    let size = prepareOutput(header)
                    present(buffer, header, size, connection)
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

    /// Returns the part that is shown, from the top left.
    private func prepareOutput(_ header: Header) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: Int(header.width), height: Int(header.height))
        let (cropped, crop) = lock.withLock { (cropFormat, cropFormat?.crop(of: cropFeed.intersection(whole))) }
        let shown = crop ?? whole
        let new = (width: Int(shown.width), height: Int(shown.height), mode: header.mode, reference: header.referencePreset && !header.windowed,
                   windowed: header.windowed)
        if let format = lock.withLock({ format }), format == new, cropped == shownFormat { return shown }
        let ready = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await output.show(width: new.width, height: new.height, mode: new.mode, referencePreset: new.reference, windowed: new.windowed, shape: cropped?.size())
            ready.signal()
        }
        ready.wait()
        if lock.withLock({ format == nil }) { log(link.interface == Link.loopback.interface ? "Showing the picture" : "Showing the Studio's picture") }
        lock.withLock { format = new; shownFormat = cropped }
        return shown
    }

    private func finish(_ buffer: MTLBuffer) {
        lock.withLock { pool.append(buffer) }
        inFlight.signal()
    }

    private func present(_ buffer: MTLBuffer, _ header: Header, _ shown: CGRect, _ connection: Connection) {
        autoreleasepool {
            let width = Int(shown.width), height = Int(shown.height), bytesPerRow = Int(header.bytesPerRow)
            let offset = Int(shown.minY) * bytesPerRow + Int(shown.minX) * (header.mode == .sdr ? 8 : 4)
            guard let drawable = layer.nextDrawable(), drawable.texture.width == width, drawable.texture.height == height,
                  let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else {
                lock.withLock { gaps += 1 }
                finish(buffer)
                return
            }
            let size = MTLSize(width: width, height: height, depth: 1)
            blit.copy(from: buffer, sourceOffset: offset, sourceBytesPerRow: bytesPerRow, sourceBytesPerImage: bytesPerRow * height, sourceSize: size,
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
        // On one Mac the other end lives in this process and connects again by itself.
        guard link.interface != Link.loopback.interface else { return }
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

    /// The mouse button went up after a drag. AppKit has no event for that.
    var onDrop: (() -> Void)?
    private var dragTimer: Timer?

    func windowDidMove(_ note: Notification) {
        save(note)
        // Moves without a pressed button are ours. Resizing at the left or bottom edge moves the window too.
        guard dragTimer == nil, NSEvent.pressedMouseButtons & 1 != 0, (note.object as? NSWindow)?.inLiveResize == false else { return }
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            timer.invalidate()
            MainActor.assumeIsolated {
                self?.dragTimer = nil
                self?.dropped(note.object as? NSWindow)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragTimer = timer
    }

    /// Rectangle places the window at the same moment. Then it has the last word.
    private func dropped(_ window: NSWindow?) {
        let frame = window?.frame
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            if window?.frame == frame { self?.onDrop?() }
        }
    }

    /// true: by hand, on letting go. false: anything else, once it is quiet.
    var onResize: ((Bool) -> Void)?
    private var quiet: DispatchWorkItem?

    func windowDidEndLiveResize(_ note: Notification) {
        quiet?.cancel()
        onResize?(true)
        save(note)
    }

    func windowDidResize(_ note: Notification) {
        guard (note.object as? NSWindow)?.inLiveResize == false else { return }
        save(note)
        quiet?.cancel()
        let work = DispatchWorkItem { [weak self] in
            // Dragging a window out of a Rectangle tile resizes it too. Wait for the end of the drag.
            if NSEvent.pressedMouseButtons & 1 != 0 { self?.windowDidResize(note) } else { self?.onResize?(false) }
        }
        quiet = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func save(_ note: Notification) {
        guard !frameName.isEmpty else { return }
        (note.object as? NSWindow)?.saveFrame(usingName: frameName)
    }
}
