import Cocoa
import CVirtualDisplay
import GradeLinkCore
import ScreenCaptureKit

struct SenderStats: Sendable {
    var captured = 0
    var sent = 0
    var superseded = 0
    var bytes = 0
    /// Capture on the Studio to panel on the MacBook, in seconds.
    var latencies: [Double] = []
    /// Draw call on the Studio to panel on the MacBook. Only filled while `drawTime` is set.
    var drawLatencies: [Double] = []
}

struct Readback {
    let mode: ColorMode
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let pixels: [UInt8]
}

/// Hands frames from the capture queue to the network thread. Holds only the newest one,
/// so a slow link costs frames instead of building up delay.
private final class Mailbox: @unchecked Sendable {
    struct Frame {
        let buffer: CVPixelBuffer
        let time: Double
        let mode: ColorMode
        let drawn: Double?
    }

    private let condition = NSCondition()
    private var frame: Frame?

    /// Returns true when an unsent frame was replaced.
    func put(_ new: Frame) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let replaced = frame != nil
        frame = new
        condition.signal()
        return replaced
    }

    func take(timeout: Double) -> Frame? {
        condition.lock()
        defer { condition.unlock() }
        if frame == nil { condition.wait(until: Date(timeIntervalSinceNow: timeout)) }
        defer { frame = nil }
        return frame
    }
}

/// Creates the virtual display, captures it and streams it to the MacBook.
final class Sender: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let width: Int
    let height: Int
    /// The MacBook shows the picture in a window instead of full screen.
    let windowed: Bool

    let host: String
    let refreshRate: Double
    private(set) var displayID: CGDirectDisplayID = 0
    @MainActor private(set) var mode: ColorMode
    /// Reads from a captured frame when it was drawn (used by `check`).
    private var drawTime: (@Sendable (CVPixelBuffer) -> Double?)?
    private var sentTimes: [UInt64: (captured: Double, drawn: Double)] = [:]
    var onReadback: (@Sendable (Readback) -> Void)?

    private var display: GLVirtualDisplay?
    private var stream: SCStream?
    private let mailbox = Mailbox()
    private let captureQueue = DispatchQueue(label: "gradelink.capture", qos: .userInteractive)
    private let lock = NSLock()
    private var stats = SenderStats()
    private var lastFrame: Mailbox.Frame?
    private var streamMode: ColorMode
    private var connected = false
    private var stopped = false
    private var referencePreset = false
    private var held: Mailbox.Frame?
    private var isHolding = false
    private var holdBuffer = HoldBuffer<Mailbox.Frame>()
    private var focusObserver: NSObjectProtocol?
    private var feedTimer: Timer?
    let feed = CleanFeedMonitor()
    private var readbackRequested = false
    /// The cable, or loopback when both ends run on this Mac.
    var link = Link.thunderbolt
    /// What Resolve's clean feed does, and whether a picture of it went out yet. Called on every change.
    @MainActor var onStatus: ((FeedStatus, Bool) -> Void)?
    /// The part of the display with Resolve's picture.
    @MainActor var onFeedArea: ((CGRect) -> Void)?
    @MainActor private var lastArea: CGRect?
    @MainActor private lazy var displayGuard = DisplayGuard()
    /// Someone pressed Stop Sharing in macOS's own menu.
    @MainActor var onUserStop: (() -> Void)?
    @MainActor private var lastStatus: (FeedStatus, Bool)?
    /// Set when a capture starts, cleared by its first frame.
    private var silentSince: Double?
    @MainActor private var silentRestarts = 0
    private var pictureSent = false
    /// SSH target of the MacBook. Set: the receiver is started from here.
    var sshTarget: String?

    init(host: String, mode: ColorMode, refreshRate: Double, width: Int = 3024, height: Int = 1964, windowed: Bool = false) {
        self.width = width
        self.height = height
        self.windowed = windowed
        self.host = host
        self.mode = mode
        self.refreshRate = refreshRate
        streamMode = mode
    }

    private var isStopped: Bool { lock.withLock { stopped } }

    /// Ends the stream and removes the virtual display. The MacBook goes back to its own desktop.
    @MainActor
    func stop() {
        lock.withLock { stopped = true; connected = false }
        feedTimer?.invalidate()
        feedTimer = nil
        if let focusObserver { NSWorkspace.shared.notificationCenter.removeObserver(focusObserver) }
        focusObserver = nil
        let old = stream
        stream = nil
        Task { try? await old?.stopCapture() }
        display = nil
    }

    /// The receiver cuts out another part now, also of a picture that stands still.
    func sendAgain() {
        if let last = lock.withLock({ connected ? lastFrame : nil }) { _ = mailbox.put(last) } else if let black = blackFrame() { _ = mailbox.put(black) }
    }

    var isConnected: Bool { lock.withLock { connected } }

    /// Numbers since the last call.
    func takeStats() -> SenderStats {
        lock.withLock {
            defer { stats = SenderStats() }
            return stats
        }
    }

    func setDrawTime(_ read: (@Sendable (CVPixelBuffer) -> Double?)?) { captureQueue.sync { drawTime = read } }

    func setReferencePreset(_ on: Bool) {
        let last = lock.withLock { referencePreset = on; return connected ? lastFrame : nil }
        // Sent again, so a still picture switches the preset too.
        if let last { _ = mailbox.put(last) }
    }

    /// Asks for the pixels of the next presented drawable (used by `check`).
    func requestReadback() { lock.withLock { readbackRequested = true } }

    @MainActor
    func start() async throws {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw ScreenRecordingMissing()
        }
        try await createDisplay()
        try await startCapture()
        // Also flushes: a still picture sends no further frame once the feed is back.
        let check: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped else { return }
                self.feed.refresh(display: self.displayID)
                self.captureQueue.async { self.flushHeld() }
                self.watchCapture()
                self.displayGuard.check()
            }
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in check() }
        focusObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in check() }
        RunLoop.main.add(timer, forMode: .common)
        feedTimer = timer
        if let sshTarget { startRemote(sshTarget) }
        Thread { [self] in networkLoop() }.start()
    }

    @MainActor
    private func createDisplay() async throws {
        display = nil
        // macOS refuses a serial that is taken, also by a display a crashed GradeLink left behind. Local ones start at 2.
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        let taken = Set(ids.prefix(Int(count)).filter { CGDisplayVendorNumber($0) == 0x474C }.map(CGDisplaySerialNumber))
        let first: UInt32 = link.interface == Link.loopback.interface ? 2 : 1
        let serial = (first ..< first + 16).first { !taken.contains($0) } ?? first
        if !taken.isEmpty { log("Leftover GradeLink displays with serials \(taken.sorted()), using \(serial)") }
        guard let display = GLVirtualDisplay(name: "GradeLink", width: UInt32(width), height: UInt32(height), refreshRate: refreshRate,
                                             serial: serial) else {
            throw LinkError("macOS refused the virtual display (private API, may have changed in an update)")
        }
        self.display = display
        displayID = display.displayID
        guard await wait(upTo: 8, until: { NSScreen.with(id: display.displayID) != nil }) else {
            throw LinkError("The virtual display never came online")
        }
        try await selectNativeMode()
        DisplayGuard.place(displayID)
    }

    /// macOS starts the display at 1512 x 982. Without this every pixel would be scaled.
    @MainActor
    private func selectNativeMode() async throws {
        let native = displayModes(displayID).first { $0.pixelWidth == width && $0.pixelHeight == height && $0.width == width }
        guard let native, CGDisplaySetDisplayMode(displayID, native, nil) == .success else {
            throw LinkError("The virtual display has no \(width) x \(height) mode")
        }
        let id = displayID
        guard await wait(upTo: 5, until: { NSScreen.with(id: id)?.frame.width == CGFloat(width) }) else {
            throw LinkError("The virtual display did not switch to \(width) x \(height)")
        }
    }

    @MainActor
    func setMode(_ new: ColorMode) async throws {
        guard new != mode else { return }
        mode = new
        try await startCapture()
    }

    @MainActor
    private func startCapture() async throws {
        if let old = stream {
            stream = nil
            try? await old.stopCapture()
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let target = content.displays.first(where: { $0.displayID == displayID }) else {
            throw LinkError("The virtual display can't be captured")
        }
        // The orange recording dot would otherwise sit in the top right corner of the picture.
        let indicator = content.windows.filter { $0.title == "StatusIndicator" }
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.pixelFormat = mode == .sdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_ARGB2101010LEPacked
        // HDR range for SDR too: measured, the SDR path is off by up to 7 codes, this one is exact.
        config.captureDynamicRange = .hdrCanonicalDisplay
        config.colorSpaceName = mode.colorSpaceName
        config.minimumFrameInterval = .zero
        config.queueDepth = 8 // frames are copied and given back at once. With 4, capture stalled for a second now and then.
        config.showsCursor = true
        captureQueue.sync { streamMode = mode }
        lock.withLock { lastFrame = nil }
        captureQueue.sync { held = nil; holdBuffer = HoldBuffer() }
        lock.withLock { silentSince = CACurrentMediaTime() }
        let new = SCStream(filter: SCContentFilter(display: target, excludingWindows: indicator), configuration: config, delegate: self)
        try new.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        try await new.startCapture()
        stream = new
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let buffer = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        // Not SCStreamFrameInfo.displayTime: that lies in the future and makes the latency look like zero.
        guard let copy = ownCopy(of: buffer) else { return }
        let frame = Mailbox.Frame(buffer: copy, time: CACurrentMediaTime(), mode: streamMode, drawn: drawTime?(copy))
        lock.withLock { stats.captured += 1; silentSince = nil }
        held = frame
        flushHeld()
    }

    /// A new capture always begins with a full frame. None for 5 s means macOS got stuck: one new try, then say so.
    @MainActor
    private func watchCapture() {
        if let area = feed.area, area != lastArea {
            lastArea = area
            log("Resolve's feed: \(Int(area.width)) x \(Int(area.height)) at \(Int(area.minX)), \(Int(area.minY))")
            onFeedArea?(area)
        }
        let (since, sent) = lock.withLock { (silentSince, pictureSent) }
        let isSilent = since.map { CACurrentMediaTime() - $0 > 5 } ?? false
        if since == nil { silentRestarts = 0 }
        if isSilent, silentRestarts == 0 {
            silentRestarts = 1
            lock.withLock { silentSince = CACurrentMediaTime() }
            log("No picture from macOS for 5 s, starting the capture again")
            Task { do { try await startCapture() } catch { log("Capture restart failed: \(error)") } }
            return
        }
        if isSilent, silentRestarts == 1 {
            silentRestarts = 2
            log("Still no picture. macOS needs a logout or restart to capture new displays again.")
        }
        let status = silentRestarts == 2 ? FeedStatus.noCapture : feed.status
        if let lastStatus, lastStatus == (status, sent) { return }
        // Resolve quit, started, or opened its feed somewhere else.
        if status != lastStatus?.0, status != .live { DisplayGuard.place(displayID) }
        lastStatus = (status, sent)
        onStatus?(status, sent)
    }

    private var copyPool: CVPixelBufferPool?

    /// All zero bytes: black in both capture formats.
    private func blackFrame() -> Mailbox.Frame? {
        let mode = captureQueue.sync { streamMode }
        let format = mode == .sdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_ARGB2101010LEPacked
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, format, nil, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) { memset(base, 0, CVPixelBufferGetDataSize(buffer)) }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return Mailbox.Frame(buffer: buffer, time: CACurrentMediaTime(), mode: mode, drawn: nil)
    }

    /// Gives ScreenCaptureKit its buffer back at once. Frames held for holding and sending made it deliver
    /// buffers it had not drawn again: now and then a frame showed a picture from seconds before.
    private func ownCopy(of source: CVPixelBuffer) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source), format = CVPixelBufferGetPixelFormatType(source)
        if let pool = copyPool, let current = CVPixelBufferPoolGetPixelBufferAttributes(pool) as? [CFString: Any],
           current[kCVPixelBufferWidthKey] as? Int != width || current[kCVPixelBufferHeightKey] as? Int != height
           || current[kCVPixelBufferPixelFormatTypeKey] as? OSType != format {
            copyPool = nil
        }
        if copyPool == nil {
            let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height, kCVPixelBufferPixelFormatTypeKey: format]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &copyPool)
        }
        var target: CVPixelBuffer?
        guard let pool = copyPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        CVPixelBufferLockBaseAddress(target, [])
        defer {
            CVPixelBufferUnlockBaseAddress(target, [])
            CVPixelBufferUnlockBaseAddress(source, .readOnly)
        }
        guard let from = CVPixelBufferGetBaseAddress(source), let to = CVPixelBufferGetBaseAddress(target) else { return nil }
        let fromRow = CVPixelBufferGetBytesPerRow(source), toRow = CVPixelBufferGetBytesPerRow(target)
        if fromRow == toRow { memcpy(to, from, fromRow * height); return target }
        for y in 0 ..< height { memcpy(to + y * toRow, from + y * fromRow, min(fromRow, toRow)) }
        return target
    }

    /// Sends the newest captured frame, unless it would show the desktop instead of Resolve's picture.
    /// Runs on the capture queue, for every frame and on the timer.
    private func flushHeld() {
        let passes = feed.passes(), now = CACurrentMediaTime()
        if passes == isHolding {
            isHolding = !passes
            let safe = isHolding ? holdBuffer.hidden() : nil
            log(isHolding ? "Resolve hid its clean feed, holding \(safe == nil ? "nothing yet" : "the last picture")" : "Clean feed is back")
            if let safe { send(safe) }
            if isHolding, let folder = ProcessInfo.processInfo.environment["GRADELINK_DUMP"] { dumpShownFrame(to: folder) }
        }
        guard passes else { return }
        holdBuffer.stillVisible(now: now)
        guard let frame = held else { return }
        held = nil
        send(frame)
        lock.withLock { pictureSent = true }
        holdBuffer.sent(frame, now: now)
    }

    /// Debugging: what the MacBook still shows a second after the hold began.
    private func dumpShownFrame(to folder: String) {
        captureQueue.asyncAfter(deadline: .now() + 1) { [self] in
            guard let frame = lock.withLock({ lastFrame }), let space = CGColorSpace(name: frame.mode.colorSpaceName) else { return }
            let image = CIImage(cvPixelBuffer: frame.buffer, options: [.colorSpace: space]).transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
            let file = URL(fileURLWithPath: folder).appendingPathComponent("hold-\(Int(Date().timeIntervalSince1970)).png")
            try? CIContext().writePNGRepresentation(of: image, to: file, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }

    private func send(_ frame: Mailbox.Frame) {
        let isConnected = lock.withLock {
            lastFrame = frame
            return connected
        }
        guard isConnected else { return }
        if mailbox.put(frame) { lock.withLock { stats.superseded += 1 } }
    }

    func stream(_ stopped: SCStream, didStopWithError error: Error) {
        // Removing the display ends the capture as well.
        if isStopped { return }
        if (error as? SCStreamError)?.code == .userStopped {
            log("Sharing was stopped in macOS's menu")
            Task { @MainActor in onUserStop?() }
            return
        }
        log("Capture stopped: \(error.localizedDescription). Restarting.")
        Task { @MainActor in
            var lastError = ""
            while !isStopped {
                try? await Task.sleep(for: .seconds(1))
                if isStopped { return }
                do {
                    // Sleep or a display change can take the virtual display away.
                    if !isOnline(displayID) {
                        log("The GradeLink display is gone, making a new one")
                        try await createDisplay()
                    }
                    try await startCapture()
                    log("Capture runs again")
                    return
                } catch {
                    if "\(error)" != lastError { log("Capture restart failed: \(error). Retrying every second.") }
                    lastError = "\(error)"
                }
            }
        }
    }

    /// Tries until it worked once. Not after that, so Esc on the MacBook stays off.
    func startRemote(_ target: String) {
        Thread { [self] in
            var reported = false
            while !isStopped, !RemoteReceiver.start(target: target) {
                if !reported { log("Can't start GradeLink on \(target) over SSH. Trying every 5 s.") }
                reported = true
                Thread.sleep(forTimeInterval: 5)
            }
        }.start()
    }

    // MARK: Network thread

    private func networkLoop() {
        var lastError = ""
        while !isStopped {
            do {
                let connection = try Connection.connect(to: host, on: link)
                log("Connected to \(host)")
                lastError = ""
                Thread { [weak self] in self?.receiveLoop(connection) }.start()
                // A still picture produces no new frames, so begin with the last one.
                if let last = lock.withLock({ connected = !stopped; return lastFrame }) { _ = mailbox.put(last) }
                // The window opens with the first frame. Without a feed yet nothing else would come.
                else if windowed, let black = blackFrame() { _ = mailbox.put(black) }
                defer {
                    lock.withLock { connected = false }
                    connection.cancel()
                }
                try sendLoop(connection)
            } catch {
                if !isStopped, "\(error)" != lastError { log("\(error). Retrying every second.") }
                lastError = "\(error)"
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private func sendLoop(_ connection: Connection) throws {
        var seq: UInt64 = 0
        while lock.withLock({ connected }) {
            guard let frame = mailbox.take(timeout: 0.5) else { continue }
            seq += 1
            CVPixelBufferLockBaseAddress(frame.buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame.buffer, .readOnly) }
            var header = Header(type: .frame)
            header.seq = seq
            header.time = frame.time
            header.width = UInt32(CVPixelBufferGetWidth(frame.buffer))
            header.height = UInt32(CVPixelBufferGetHeight(frame.buffer))
            header.bytesPerRow = UInt32(CVPixelBufferGetBytesPerRow(frame.buffer))
            header.payloadSize = header.bytesPerRow * header.height
            header.mode = frame.mode
            header.referencePreset = lock.withLock { referencePreset }
            header.windowed = windowed
            header.wantsReadback = lock.withLock {
                defer { readbackRequested = false }
                return readbackRequested
            }
            if let drawn = frame.drawn { lock.withLock { sentTimes[seq] = (frame.time, drawn) } }
            try connection.send(header, payload: UnsafeRawBufferPointer(start: CVPixelBufferGetBaseAddress(frame.buffer), count: Int(header.payloadSize)))
            lock.withLock {
                stats.sent += 1
                stats.bytes += Int(header.payloadSize)
            }
        }
        throw LinkError("Connection lost")
    }

    private func receiveLoop(_ connection: Connection) {
        do {
            while true {
                let header = try connection.readHeader()
                switch header.type {
                case .ping:
                    var pong = Header(type: .pong)
                    pong.time = header.time
                    pong.time2 = CACurrentMediaTime()
                    try connection.send(pong)
                case .presented:
                    lock.withLock {
                        guard stats.latencies.count < 1_000_000 else { return }
                        stats.latencies.append(header.time)
                        if let sent = sentTimes.removeValue(forKey: header.seq) {
                            stats.drawLatencies.append(sent.captured + header.time - sent.drawn)
                        }
                    }
                case .readback:
                    var pixels = [UInt8](repeating: 0, count: Int(header.payloadSize))
                    try pixels.withUnsafeMutableBytes(connection.read(into:))
                    onReadback?(Readback(mode: header.mode, width: Int(header.width), height: Int(header.height), bytesPerRow: Int(header.bytesPerRow), pixels: pixels))
                case .frame, .pong:
                    throw LinkError("Unexpected message")
                }
            }
        } catch {
            lock.withLock { connected = false }
            connection.cancel()
        }
    }
}
