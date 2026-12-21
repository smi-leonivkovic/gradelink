import Foundation

/// 10-bit test pattern as packed l10r pixels (2 bits alpha, then R, G, B).
public enum TestPattern {
    /// Luminance patches for a meter, left to right.
    public static let patchNits: [Double] = [0, 1, 5, 10, 48, 100, 203, 400, 600, 1000]

    public static func pack(_ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        3 << 30 | UInt32(r) << 20 | UInt32(g) << 10 | UInt32(b)
    }

    public static func unpack(_ p: UInt32) -> (r: Int, g: Int, b: Int) {
        (Int(p >> 20 & 1023), Int(p >> 10 & 1023), Int(p & 1023))
    }

    /// Nits to 10-bit PQ code (ST 2084).
    public static func pqCode(nits: Double) -> Int {
        let y = pow(max(nits, 0) / 10000, 2610.0 / 16384)
        let e = pow((3424.0 / 4096 + 2413.0 / 128 * y) / (1 + 2392.0 / 128 * y), 2523.0 / 32)
        return Int((e * 1023).rounded())
    }

    /// Top to bottom: colour bars, gray/R/G/B ramps with every code, patches, noise.
    /// The noise hits all code combinations; it is what catches a lossy or resampling step.
    public static func make(width: Int, height: Int, mode: ColorMode) -> [UInt32] {
        let bars = [(1, 1, 1), (1, 1, 0), (0, 1, 1), (0, 1, 0), (1, 0, 1), (1, 0, 0), (0, 0, 1), (0, 0, 0)]
        let barLevel = mode == .sdr ? 767 : pqCode(nits: 100)
        let patches = mode == .sdr
            ? (0 ..< 10).map { $0 * 1023 / 9 }
            : patchNits.map(pqCode)
        var out = [UInt32](repeating: 0, count: width * height)
        var rng: UInt32 = 0x9E37_79B9
        for y in 0 ..< height {
            let band = y * 20 / height
            for x in 0 ..< width {
                let ramp = x * 1024 / width
                let pixel: UInt32
                switch band {
                case 0 ..< 5:
                    let b = bars[x * 8 / width]
                    pixel = pack(b.0 * barLevel, b.1 * barLevel, b.2 * barLevel)
                case 5 ..< 8: pixel = pack(ramp, ramp, ramp)
                case 8: pixel = pack(ramp, 0, 0)
                case 9: pixel = pack(0, ramp, 0)
                case 10: pixel = pack(0, 0, ramp)
                case 11 ..< 17:
                    let v = patches[x * 10 / width]
                    pixel = pack(v, v, v)
                default:
                    rng ^= rng << 13
                    rng ^= rng >> 17
                    rng ^= rng << 5
                    pixel = 3 << 30 | rng & 0x3FFF_FFFF
                }
                out[y * width + x] = pixel
            }
        }
        return out
    }

    public struct Difference: Sendable {
        public var samples = 0
        public var exact = 0
        public var offByOne = 0
        public var largest = 0
        public var worst = ""
        public var exactPercent: Double { samples == 0 ? 0 : 100 * Double(exact) / Double(samples) }
        /// The plan's N1: within 1 code value at 10-bit.
        public var passes: Bool { samples > 0 && largest <= 1 }
    }

    /// Compares every channel of every pixel.
    public static func compare(_ want: [UInt32], _ got: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> Difference {
        var d = Difference()
        guard want.count == width * height, got.count >= bytesPerRow * height, bytesPerRow >= width * 4 else { return d }
        for y in 0 ..< height {
            for x in 0 ..< width {
                let w = unpack(want[y * width + x])
                let g = unpack(got.loadUnaligned(fromByteOffset: y * bytesPerRow + x * 4, as: UInt32.self))
                for delta in [abs(w.r - g.r), abs(w.g - g.g), abs(w.b - g.b)] {
                    d.samples += 1
                    if delta == 0 { d.exact += 1 }
                    if delta == 1 { d.offByOne += 1 }
                    if delta > d.largest {
                        d.largest = delta
                        d.worst = "x\(x) y\(y) want \(w) got \(g)"
                    }
                }
            }
        }
        return d
    }
}
