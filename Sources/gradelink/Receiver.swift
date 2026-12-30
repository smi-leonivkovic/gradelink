import Cocoa
import CVirtualDisplay
import GradeLinkCore
import IOKit.pwr_mgt
import Metal
import QuartzCore

/// Fullscreen output, or a resizable window for the window formats. Frames are copied into the drawable byte for byte, there is no shader in the path.
@MainActor
final class OutputWindow {
    let layer = CAMetalLayer()
    private let window: KeyWindow
    private let overlay = CATextLayer()
    private var originalMode: CGDisplayMode?
    private var displayID: CGDirectDisplayID?
    var statsVisible = false { didSet { overlay.isHidden = !statsVisible } }
    var isVisible: Bool { window.isVisible }
    private(set) var isWindowed = false
    private let closer = WindowCloser()

    init(device: MTLDevice) {
        layer.device = device
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.wantsExtendedDynamicRangeContent = true
        // The panel's native mode makes this 1:1. Nearest keeps a mistake visible instead of softly blurred.
        layer.magnificationFilter = .nearest
        layer.minificationFilter = .nearest

        window = KeyWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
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
    }

    func show(width: Int, height: Int, mode: ColorMode, referencePreset: Bool, windowed: Bool = false) async {
        if windowed { return showWindowed(width: width, height: height, mode: mode) }
        let wasWindowed = isWindowed
        if wasWindowed { leaveWindow() }
        let screen = NSScreen.screens.first {
            CGDisplayIsBuiltin(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0) != 0
        } ?? NSScreen.main
        guard let screen, let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return }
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
        let builtIn = NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
            .first { CGDisplayIsBuiltin($0) != 0 }
        if let id = displayID ?? builtIn, GLSetDisplayPreset(id, saved) { UserDefaults.standard.removeObject(forKey: Self.presetKey) }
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

    /// A window next to other apps: the MacBook keeps its resolution and preset, the picture is scaled to the window.
    private func showWindowed(width: Int, height: Int, mode: ColorMode) {
        restorePreset()
        if let id = displayID, let originalMode { CGDisplaySetDisplayMode(id, originalMode, nil) }
        originalMode = nil
        let screen = NSScreen.screens.first {
            CGDisplayIsBuiltin(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0) != 0
        } ?? NSScreen.main
        guard let screen else { return }
        let aspect = NSSize(width: width, height: height)
        let reshape = !isWindowed || !window.isVisible || window.contentAspectRatio != aspect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if reshape {
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = "GradeLink"
            window.level = .floating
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
        isWindowed = true
        if !window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Back to the borderless full-screen window. `show` then sets size, mode and frame.
    private func leaveWindow() {
        window.delegate = nil
        window.styleMask = .borderless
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
            item.button?.image = NSImage(systemSymbolName: "display", accessibilityDescription: "GradeLink")
            item.menu = menu
            statusItem = item
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [output] event in
            if event.keyCode == 53 { NSApp.terminate(nil); return nil } // Esc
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
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "GradeLink is showing the Studio's picture" as CFString, &sleepAssertion)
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
        IOPMAssertionRelease(sleepAssertion)
        guard lock.withLock({ defer { format = nil }; return format != nil }) else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if lock.withLock({ format == nil }) { NSApp.terminate(nil) }
        }
    }
}

/// Closing the picture window quits the receiver, which hands the MacBook back as it was.
final class WindowCloser: NSObject, NSWindowDelegate {
    func windowWillClose(_: Notification) { NSApp.terminate(nil) }
}
