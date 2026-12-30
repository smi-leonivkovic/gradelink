import Cocoa
import GradeLinkCore

private final class ReadbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Readback?
    func put(_ new: Readback) { lock.withLock { value = new } }
    func take() -> Readback? { lock.withLock { defer { value = nil }; return value } }
}

/// Measures the whole chain: pattern on the virtual display -> capture -> cable -> drawable on the MacBook -> back.
@MainActor
func runCheck(host: String, refreshRate: Double, seconds: Double, width: Int, height: Int) async throws -> Bool {
    let sender = Sender(host: host, mode: .sdr, refreshRate: refreshRate, width: width, height: height)
    let box = ReadbackBox()
    sender.feed.setBypassed(true)
    sender.onReadback = { box.put($0) }
    try await sender.start()
    guard await wait(upTo: 10, until: { sender.isConnected }) else { throw LinkError("No receiver at \(host). Start GradeLink on the MacBook first") }
    var passed = true
    let cases: [(name: String, mode: ColorMode, grayGamma: Double?)] = [("SDR", .sdr, nil), ("SDR Rec.709-A ramp", .sdr, 1.961), ("HDR PQ", .hdr, nil)]
    for (name, mode, grayGamma) in cases {
        try await sender.setMode(mode)
        guard let screen = NSScreen.with(id: sender.displayID) else { throw LinkError("The virtual display is gone") }
        let pattern = try PatternWindow(screen: screen, mode: mode, grayGamma: grayGamma)
        defer { pattern.close() }
        try await Task.sleep(for: .seconds(2))

        // The first frames after a switch can still be in the old mode.
        var result: Readback?
        for _ in 0 ..< 5 where result?.mode != mode {
            sender.requestReadback()
            _ = await wait(upTo: 3) { result = box.take(); return result != nil }
        }
        guard let result, result.mode == mode, result.width == sender.width, result.height == sender.height else { throw LinkError("No picture came back from the MacBook") }
        let d = result.pixels.withUnsafeBytes {
            TestPattern.compare(pattern.pixels, $0, width: result.width, height: result.height, bytesPerRow: result.bytesPerRow,
                                mode: mode, decode: grayGamma.map(TestPattern.grayDecoder(gamma:)) ?? { $0 })
        }
        print(String(format: "%@: %@  largest error %d code(s), %.3f%% exact, %d samples", name, d.passes ? "PASS" : "FAIL", d.largest, d.exactPercent, d.samples))
        if d.largest > 1 { print("  worst: \(d.worst)") }

        if grayGamma != nil {
            passed = passed && d.passes
            continue
        }
        let stamps = pattern.stamps
        pattern.stamped = true
        sender.setDrawTime { stamps.drawTime(of: $0) }
        defer { sender.setDrawTime(nil) }
        try await Task.sleep(for: .seconds(1))
        _ = sender.takeStats()
        let start = CACurrentMediaTime()
        try await Task.sleep(for: .seconds(seconds))
        let elapsed = CACurrentMediaTime() - start
        let s = sender.takeStats()
        let sorted = s.drawLatencies.sorted()
        func percentile(_ p: Double) -> Double { sorted.isEmpty ? .nan : sorted[Int(Double(sorted.count - 1) * p)] * 1000 }
        let fps = Double(s.sent) / elapsed
        let inTime = percentile(0.99) < 80 && Double(sorted.count) > Double(s.sent) * 0.98
        let smooth = fps >= 25 && s.superseded == 0
        print(String(format: "  %.1f fps, %.2f Gbit/s, superseded %d of %d captured  %@", fps, Double(s.bytes) * 8 / elapsed / 1e9, s.superseded, s.captured, smooth ? "PASS" : "FAIL"))
        print(String(format: "  draw to panel median %.1f ms, 99%% %.1f ms, max %.1f ms, %d of %d frames shown  %@", percentile(0.5), percentile(0.99), percentile(1), sorted.count, s.sent, inTime ? "PASS" : "FAIL"))
        passed = passed && d.passes && inTime && smooth
    }
    return passed
}
