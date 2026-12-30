import CoreGraphics
import Foundation

/// How the pixels on the wire are to be read. Both use P3-D65 primaries.
public enum ColorMode: UInt32, Sendable {
    /// Display P3, sRGB curve, half float. Rec.709 material is converted into it by the system on the Studio.
    /// 10 bits aren't enough here: gamma 2.4 shadows then lose about 100 of 1024 levels (measured).
    case sdr = 0
    /// P3-D65 with the ST 2084 (PQ) curve, 10-bit, absolute: 1.0 linear is 100 nits.
    case hdr = 1

    public init?(name: String) {
        switch name {
        case "sdr": self = .sdr
        case "hdr": self = .hdr
        default: return nil
        }
    }

    public var bytesPerPixel: Int { self == .sdr ? 8 : 4 }
    public var name: String { self == .sdr ? "SDR" : "HDR PQ" }
    public var colorSpaceName: CFString { self == .sdr ? CGColorSpace.displayP3 : CGColorSpace.displayP3_PQ }
}

/// Size of the virtual display on the Studio, and how the MacBook shows it.
public enum StreamFormat: String, CaseIterable, Sendable {
    /// The whole panel of a 14-inch MacBook Pro, pixel for pixel.
    case panel
    /// The same for the 16-inch one.
    case panel16
    /// A 9:16 window next to other apps, for vertical timelines.
    case vertical
    /// A 16:9 window next to other apps.
    case wide

    /// The window format for a window of this shape. Wider than tall means 16:9.
    public static func fitting(width: Double, height: Double) -> StreamFormat { width > height ? .wide : .vertical }

    public var isWindowed: Bool { self == .vertical || self == .wide }

    public func size(belowNotch: Bool = false) -> (width: Int, height: Int) {
        switch self {
        case .panel: (3024, belowNotch ? 1890 : 1964)
        case .panel16: (3456, belowNotch ? 2160 : 2234)
        case .vertical: (1080, 1920)
        case .wide: (1920, 1080)
        }
    }

    public var title: String {
        switch self {
        case .panel: "Full panel, 14-inch MacBook Pro (3024 × 1964)"
        case .panel16: "Full panel, 16-inch MacBook Pro (3456 × 2234)"
        case .vertical: "Vertical window, 9:16 (1080 × 1920)"
        case .wide: "Wide window, 16:9 (1920 × 1080)"
        }
    }
}

public enum MessageType: UInt32, Sendable {
    case frame = 1 // Studio -> MacBook, payload: pixels
    case presented = 2 // MacBook -> Studio, time: when the frame hit the panel (receiver clock)
    case ping = 3 // MacBook -> Studio, time: receiver clock
    case pong = 4 // Studio -> MacBook, time: echoed ping, time2: sender clock
    case readback = 5 // MacBook -> Studio, payload: pixels of the drawable that was presented
}

/// Fixed 64-byte little-endian header in front of every message.
public struct Header: Equatable, Sendable {
    public static let size = 64
    public static let magic: UInt32 = 0x324B_4C47 // "GLK2"
    /// 8K at 8 bytes per pixel. Anything larger is a corrupt or hostile header.
    public static let maxPayload = 7680 * 4320 * 8

    public var type: MessageType
    public var seq: UInt64 = 0
    public var time: Double = 0
    public var time2: Double = 0
    public var width: UInt32 = 0
    public var height: UInt32 = 0
    public var bytesPerRow: UInt32 = 0
    public var mode: ColorMode = .sdr
    public var wantsReadback = false
    /// Switch the MacBook to the reference mode that fits `mode`.
    public var referencePreset = false
    /// Show the picture in a resizable window instead of full screen.
    public var windowed = false
    public var payloadSize: UInt32 = 0

    public init(type: MessageType) { self.type = type }

    public func encoded() -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(Header.size)
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        put(Header.magic)
        put(type.rawValue)
        put(seq)
        put(time.bitPattern)
        put(time2.bitPattern)
        put(width)
        put(height)
        put(bytesPerRow)
        put(mode.rawValue)
        put(UInt32((wantsReadback ? 1 : 0) | (referencePreset ? 2 : 0) | (windowed ? 4 : 0)))
        put(payloadSize)
        out.append(contentsOf: [UInt8](repeating: 0, count: Header.size - out.count))
        return out
    }

    public init?(_ bytes: [UInt8]) {
        guard bytes.count == Header.size else { return nil }
        func u32(_ at: Int) -> UInt32 { (0 ..< 4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) } }
        func u64(_ at: Int) -> UInt64 { UInt64(u32(at)) | UInt64(u32(at + 4)) << 32 }
        guard u32(0) == Header.magic, let type = MessageType(rawValue: u32(4)), let mode = ColorMode(rawValue: u32(44)) else { return nil }
        self.type = type
        self.mode = mode
        seq = u64(8)
        time = Double(bitPattern: u64(16))
        time2 = Double(bitPattern: u64(24))
        width = u32(32)
        height = u32(36)
        bytesPerRow = u32(40)
        wantsReadback = u32(48) & 1 != 0
        referencePreset = u32(48) & 2 != 0
        windowed = u32(48) & 4 != 0
        payloadSize = u32(52)
        guard Int(payloadSize) <= Header.maxPayload else { return nil }
        if type == .frame || type == .readback {
            guard width > 0, height > 0, UInt64(bytesPerRow) >= UInt64(width) * UInt64(mode.bytesPerPixel),
                  UInt64(bytesPerRow) * UInt64(height) == UInt64(payloadSize) else { return nil }
        }
    }
}
