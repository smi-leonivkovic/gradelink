import Cocoa
import GradeLinkCore
import Metal
import QuartzCore

/// Shows the test pattern 1:1 on the virtual display and redraws it on every refresh.
@MainActor
final class PatternWindow: NSObject {
    let pixels: [UInt32]
    private let window: NSWindow
    private let layer = CAMetalLayer()
    private let queue: MTLCommandQueue
    private let texture: MTLTexture
    private var link: CADisplayLink?
    let stamps = DrawStamps()
    /// Writes a frame number into the first 16 pixels, so a captured frame can be traced to its draw call.
    var stamped = false

    /// `grayGamma` shows a gray ramp tagged as Rec.709 with that power curve instead of the P3 pattern.
    init(screen: NSScreen, mode: ColorMode, grayGamma: Double? = nil) throws {
        let width = Int(screen.frame.width), height = Int(screen.frame.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgr10a2Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let texture = device.makeTexture(descriptor: descriptor) else { throw LinkError("No Metal device") }
        let pixels = grayGamma == nil ? TestPattern.make(width: width, height: height, mode: mode) : TestPattern.grayRamp(width: width, height: height)
        pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4)
        }
        self.pixels = pixels
        self.queue = queue
        self.texture = texture
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        layer.device = device
        layer.pixelFormat = .bgr10a2Unorm
        layer.framebufferOnly = false
        layer.isOpaque = true
        layer.contentsScale = 1
        layer.drawableSize = CGSize(width: width, height: height)
        layer.colorspace = grayGamma.flatMap(Self.rec709(gamma:)) ?? CGColorSpace(name: mode.colorSpaceName)
        layer.wantsExtendedDynamicRangeContent = true
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.ignoresMouseEvents = true
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        link = screen.displayLink(target: self, selector: #selector(draw))
        link?.add(to: .main, forMode: .common)
    }

    private static func rec709(gamma: Double) -> CGColorSpace? {
        let white: [CGFloat] = [0.95047, 1, 1.08883], black: [CGFloat] = [0, 0, 0]
        let matrix: [CGFloat] = [0.4124564, 0.2126729, 0.0193339, 0.3575761, 0.7151522, 0.1191920, 0.1804375, 0.0721750, 0.9503041]
        return CGColorSpace(calibratedRGBWhitePoint: white, blackPoint: black, gamma: [gamma, gamma, gamma], matrix: matrix)
    }

    @objc private func draw() {
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, to: drawable.texture)
        if stamped {
            let number = stamps.next()
            let bits = (0 ..< DrawStamps.bits).map { number >> $0 & 1 == 1 ? UInt32.max : 3 << 30 }
            if let buffer = queue.device.makeBuffer(bytes: bits, length: bits.count * 4, options: .storageModeShared) {
                blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: bits.count * 4, sourceBytesPerImage: bits.count * 4,
                          sourceSize: MTLSize(width: bits.count, height: 1, depth: 1),
                          to: drawable.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            }
        }
        blit.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    func close() {
        link?.invalidate()
        window.orderOut(nil)
    }
}

/// Draw times by frame number.
final class DrawStamps: @unchecked Sendable {
    static let bits = 16
    private let lock = NSLock()
    private var times: [Int: Double] = [:]
    private var last = 0

    func next() -> Int {
        lock.withLock {
            last = (last + 1) & 0xFFFF
            times[last] = CACurrentMediaTime()
            return last
        }
    }

    func drawTime(of buffer: CVPixelBuffer) -> Double? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let row = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let mode: ColorMode = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf ? .sdr : .hdr
        let number = (0 ..< Self.bits).reduce(0) { $0 | (TestPattern.codes(row, $1, mode: mode).g > 511 ? 1 << $1 : 0) }
        return lock.withLock { times.removeValue(forKey: number) }
    }
}
