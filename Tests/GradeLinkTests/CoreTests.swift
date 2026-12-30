@testable import GradeLinkCore
import XCTest

final class CoreTests: XCTestCase {
    private func frameHeader() -> Header {
        var h = Header(type: .frame)
        h.seq = 0x1_0000_0002
        h.time = 1234.5678
        h.time2 = -0.25
        h.width = 3024
        h.height = 1964
        h.bytesPerRow = 12096
        h.mode = .hdr
        h.wantsReadback = true
        h.referencePreset = true
        h.payloadSize = 12096 * 1964
        return h
    }

    func testWindowedFlagRoundTripsAndOldHeadersStayFullScreen() {
        var h = frameHeader()
        XCTAssertEqual(Header(h.encoded())?.windowed, false)
        h.windowed = true
        let decoded = Header(h.encoded())
        XCTAssertEqual(decoded?.windowed, true)
        XCTAssertEqual(decoded?.referencePreset, true)
        XCTAssertEqual(decoded?.wantsReadback, true)
    }

    func testStreamFormats() {
        XCTAssertTrue(StreamFormat.panel.size(belowNotch: true) == (3024, 1890))
        XCTAssertTrue(StreamFormat.panel16.size() == (3456, 2234))
        XCTAssertFalse(StreamFormat.panel16.isWindowed)
        XCTAssertTrue(StreamFormat.vertical.size() == (1080, 1920))
        XCTAssertTrue(StreamFormat.wide.size() == (1920, 1080))
        XCTAssertFalse(StreamFormat.panel.isWindowed)
        XCTAssertTrue(StreamFormat.vertical.isWindowed)
        // Stored by raw value in the defaults.
        XCTAssertEqual(StreamFormat(rawValue: "vertical"), .vertical)
    }

    func testHeaderRoundTrip() {
        let bytes = frameHeader().encoded()
        XCTAssertEqual(bytes.count, Header.size)
        XCTAssertEqual(Header(bytes), frameHeader())
    }

    func testHeaderRejectsBadInput() {
        var bytes = frameHeader().encoded()
        XCTAssertNil(Header(Array(bytes.dropLast())))
        bytes[0] ^= 1
        XCTAssertNil(Header(bytes))

        var wrongSize = frameHeader()
        wrongSize.payloadSize -= 1
        XCTAssertNil(Header(wrongSize.encoded()))

        var narrowRows = frameHeader()
        narrowRows.bytesPerRow = 12092
        narrowRows.payloadSize = 12092 * 1964
        XCTAssertNil(Header(narrowRows.encoded()))

        var huge = Header(type: .ping)
        huge.payloadSize = .max
        XCTAssertNil(Header(huge.encoded()))
    }

    func testClockSyncPrefersShortestRoundTrip() throws {
        var clock = ClockSync()
        XCTAssertNil(clock.offset)
        clock.add(pingSent: 10, remote: 110.009, pongReceived: 10.010) // delayed on the way there
        clock.add(pingSent: 11, remote: 111.0002, pongReceived: 11.0004)
        XCTAssertEqual(try XCTUnwrap(clock.offset), 100, accuracy: 1e-6)
    }

    func testPQReferencePoints() {
        XCTAssertEqual(TestPattern.pqCode(nits: 0), 0)
        XCTAssertEqual(TestPattern.pqCode(nits: 100), 520)
        XCTAssertEqual(TestPattern.pqCode(nits: 1000), 769)
        XCTAssertEqual(TestPattern.pqCode(nits: 10000), 1023)
    }

    func testPatternRampHasEveryCode() {
        let p = TestPattern.make(width: 3024, height: 1964, mode: .sdr)
        let row = 1964 * 6 / 20
        XCTAssertEqual(Set((0 ..< 3024).map { TestPattern.unpack(p[row * 3024 + $0]).r }).count, 1024)
    }

    func testCompareFindsSingleCodeError() {
        let want = TestPattern.make(width: 64, height: 40, mode: .hdr)
        var got = want
        XCTAssertEqual(got.withUnsafeBytes { TestPattern.compare(want, $0, width: 64, height: 40, bytesPerRow: 256, mode: .hdr) }.exactPercent, 100)
        got[5] = TestPattern.pack(500, 0, 0)
        let d = got.withUnsafeBytes { TestPattern.compare(want, $0, width: 64, height: 40, bytesPerRow: 256, mode: .hdr) }
        XCTAssertFalse(d.passes)
        let empty = [UInt32]().withUnsafeBytes { TestPattern.compare(want, $0, width: 64, height: 40, bytesPerRow: 256, mode: .hdr) }
        XCTAssertFalse(empty.passes)
    }

    func testSDRNeedsEightBytesPerPixel() {
        var h = frameHeader()
        h.mode = .sdr
        XCTAssertNil(Header(h.encoded()))
        h.bytesPerRow *= 2
        h.payloadSize *= 2
        XCTAssertEqual(Header(h.encoded()), h)
    }

    /// The reason SDR is sent as half float.
    func testHalfFloatKeepsEveryRec709ACode() {
        let decode = TestPattern.grayDecoder(gamma: 1.961)
        for code in 0 ..< 1024 {
            let linear = pow(Double(code) / 1023, 1.961)
            let p3 = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
            let half = Float16(p3).bitPattern
            let got = [half, half, half, Float16(1).bitPattern].withUnsafeBytes { TestPattern.codes($0.baseAddress!, 0, mode: .sdr, decode: decode) }
            XCTAssertEqual(got.g, code)
        }
    }

    func testBrokenHalfFloatFailsInsteadOfCrashing() {
        let nan = [UInt16](repeating: Float16.nan.bitPattern, count: 4)
        XCTAssertEqual(nan.withUnsafeBytes { TestPattern.codes($0.baseAddress!, 0, mode: .sdr) }.r, -1023)
    }

    func testLinkStateIgnoresHiccupsAndReportsOnce() {
        var link = LinkState()
        XCTAssertNil(link.update(reachable: false))
        XCTAssertEqual(link.update(reachable: true), true)
        XCTAssertNil(link.update(reachable: true))
        XCTAssertNil(link.update(reachable: false))
        XCTAssertNil(link.update(reachable: false))
        XCTAssertNil(link.update(reachable: true)) // back in time, no event
        XCTAssertNil(link.update(reachable: false))
        XCTAssertNil(link.update(reachable: false))
        XCTAssertEqual(link.update(reachable: false), false)
        XCTAssertEqual(link.update(reachable: true), true) // asks again after a replug
    }

    func testFeedGateHoldsWhileResolveIsInTheBackground() {
        var gate = FeedGate()
        XCTAssertTrue(gate.passes(feedVisible: nil, resolveActive: false, now: 0)) // no clean feed in use
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, now: 1)) // may still be the desktop
        XCTAssertTrue(gate.passes(feedVisible: true, resolveActive: true, now: 1.2))
        XCTAssertFalse(gate.passes(feedVisible: false, resolveActive: false, now: 2))
        XCTAssertFalse(gate.passes(feedVisible: false, resolveActive: false, now: 3600))
        XCTAssertFalse(gate.passes(feedVisible: false, resolveActive: true, now: 3601)) // on its way back
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, now: 3601.1))
        XCTAssertTrue(gate.passes(feedVisible: true, resolveActive: true, now: 3601.3))
    }

    func testWindowLayoutsStayOnScreenAndKeepTheirShape() {
        for screen in [CGRect(x: 0, y: 0, width: 1800, height: 1130), CGRect(x: -904, y: 1169, width: 3440, height: 1410)] {
            for aspect in [CGSize(width: 1080, height: 1920), CGSize(width: 1920, height: 1080)] {
                for layout in WindowLayout.allCases {
                    let frame = layout.frame(aspect: aspect, in: screen)
                    XCTAssertTrue(screen.contains(frame), "\(layout)")
                    XCTAssertEqual(frame.width / frame.height, aspect.width / aspect.height, accuracy: 0.01)
                    XCTAssertEqual(WindowLayout.snapped(frame, in: screen), frame, "\(layout)")
                }
            }
        }
    }

    func testWindowSnapsToNearEdgesOnly() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        func origin(_ x: CGFloat, _ y: CGFloat) -> CGPoint { WindowLayout.snapped(CGRect(x: x, y: y, width: 200, height: 300), in: screen).origin }
        XCTAssertEqual(origin(400, 250), CGPoint(x: 400, y: 250)) // free
        XCTAssertEqual(origin(40, 250), CGPoint(x: 0, y: 250)) // left edge
        XCTAssertEqual(origin(770, 460), CGPoint(x: 800, y: 500)) // top right corner
        XCTAssertEqual(origin(-80, -50), CGPoint(x: 0, y: 0)) // hanging over comes back
    }

    func testNearlyFullHeightFillsTheScreen() {
        let screen = CGRect(x: 0, y: 40, width: 1800, height: 1080)
        XCTAssertEqual(WindowLayout.filled(CGRect(x: 100, y: 60, width: 590, height: 1049), in: screen).height, 1080, accuracy: 1)
        XCTAssertEqual(WindowLayout.filled(CGRect(x: 100, y: 60, width: 590, height: 1049), in: screen).minY, 40, accuracy: 1)
        XCTAssertTrue(screen.contains(WindowLayout.filled(CGRect(x: -20, y: 0, width: 700, height: 1244), in: screen))) // too high
        let small = CGRect(x: 100, y: 100, width: 450, height: 800)
        XCTAssertEqual(WindowLayout.filled(small, in: screen), small)
    }

    func testDisplayTouchesOthersAtACornerOnly() {
        let setups = [[CGRect(x: 0, y: 0, width: 1800, height: 1169)],
                      [CGRect(x: 0, y: 0, width: 1800, height: 1169), CGRect(x: -904, y: -1440, width: 3440, height: 1440)],
                      [CGRect(x: 0, y: 0, width: 1920, height: 1080), CGRect(x: 1920, y: 0, width: 1920, height: 1080), CGRect(x: -1920, y: 0, width: 1920, height: 1080)]]
        for displays in setups {
            for size in [CGSize(width: 1920, height: 1920), CGSize(width: 3024, height: 1964)] {
                let spot = DisplayPlacement.corner(for: size, beside: displays)
                XCTAssertNotNil(spot)
                XCTAssertTrue(DisplayPlacement.isCorner(CGRect(origin: spot!, size: size), beside: displays))
            }
        }
        XCTAssertFalse(DisplayPlacement.isCorner(CGRect(x: -1920, y: 0, width: 1920, height: 1920), beside: setups[0])) // shared edge
        XCTAssertFalse(DisplayPlacement.isCorner(CGRect(x: -100, y: 1000, width: 1920, height: 1920), beside: setups[0])) // overlap
    }

    func testDisplayGoesUnderAnExistingFeed() {
        let displays = [CGRect(x: 0, y: 0, width: 1800, height: 1169), CGRect(x: -904, y: -1440, width: 3440, height: 1440)]
        let size = CGSize(width: 1920, height: 1920)
        XCTAssertEqual(DisplayPlacement.under(feed: CGRect(x: -1080, y: 0, width: 1080, height: 1920), size: size, beside: displays), CGPoint(x: -1920, y: 0))
        XCTAssertNil(DisplayPlacement.under(feed: displays[0], size: size, beside: displays)) // the feed is on the MacBook's own screen
    }

    func testStrayWindowsLandInsideTheScreen() {
        let display = CGRect(x: -1920, y: 0, width: 1920, height: 1920), area = CGRect(x: 0, y: 39, width: 1800, height: 1130)
        let chrome = DisplayPlacement.rescued(CGRect(x: -1920, y: 30, width: 960, height: 1890), from: display, to: area)
        XCTAssertEqual(chrome, CGRect(x: 0, y: 39, width: 960, height: 1130)) // too high for the screen
        let small = DisplayPlacement.rescued(CGRect(x: -400, y: 1800, width: 400, height: 300), from: display, to: area)
        XCTAssertTrue(area.contains(small))
        XCTAssertEqual(small.size, CGSize(width: 400, height: 300))
    }

    func testCropFollowsTheFeed() {
        let square = CGRect(x: 0, y: 0, width: 1920, height: 1920)
        XCTAssertEqual(StreamFormat.vertical.crop(of: square), CGRect(x: 420, y: 0, width: 1080, height: 1920))
        XCTAssertEqual(StreamFormat.wide.crop(of: square), CGRect(x: 0, y: 420, width: 1920, height: 1080))
        // Resolve kept a feed window from an earlier, tall display.
        let old = CGRect(x: 840, y: 0, width: 1080, height: 1920)
        XCTAssertEqual(StreamFormat.vertical.crop(of: old), old)
        XCTAssertEqual(StreamFormat.wide.crop(of: old), CGRect(x: 840, y: 656, width: 1080, height: 607))
    }

    func testResizingPicksTheFormat() {
        XCTAssertEqual(StreamFormat.fitting(width: 1720, height: 1410), .wide) // half an ultrawide in Rectangle
        XCTAssertEqual(StreamFormat.fitting(width: 900, height: 1130), .vertical) // half a MacBook
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(WindowLayout.trimmed(frame, to: CGSize(width: 1920, height: 1080)), CGRect(x: 100, y: 250, width: 800, height: 450))
        XCTAssertEqual(WindowLayout.trimmed(frame, to: CGSize(width: 1080, height: 1920)).height, 600)
    }

    func testFeedStatusSaysWhatToDo() {
        XCTAssertEqual(FeedStatus(resolveRunning: false, feedVisible: nil, activeFor: nil), .resolveClosed)
        XCTAssertEqual(FeedStatus(resolveRunning: true, feedVisible: nil, activeFor: 10), .notPicked)
        XCTAssertEqual(FeedStatus(resolveRunning: true, feedVisible: false, activeFor: nil), .background)
        XCTAssertEqual(FeedStatus(resolveRunning: true, feedVisible: false, activeFor: 0.5), .background) // on its way back
        XCTAssertEqual(FeedStatus(resolveRunning: true, feedVisible: false, activeFor: 2), .notPicked)
        XCTAssertEqual(FeedStatus(resolveRunning: true, feedVisible: true, activeFor: 2), .live)
    }

    func testFeedGateSendsNothingWithoutAFeedOnTheSameMac() {
        var gate = FeedGate(requiresFeed: true)
        XCTAssertFalse(gate.passes(feedVisible: nil, resolveActive: false, now: 0))
        XCTAssertFalse(gate.passes(feedVisible: nil, resolveActive: true, now: 5))
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, now: 6))
        XCTAssertTrue(gate.passes(feedVisible: true, resolveActive: true, now: 6.2))
        var plain = FeedGate()
        XCTAssertTrue(plain.passes(feedVisible: nil, resolveActive: false, now: 0))
    }

    func testFeedGateReleasesWhenTheFeedIsSwitchedOff() {
        var gate = FeedGate()
        XCTAssertFalse(gate.passes(feedVisible: false, resolveActive: true, now: 0))
        XCTAssertTrue(gate.passes(feedVisible: false, resolveActive: true, now: 2))
        XCTAssertTrue(gate.passes(feedVisible: nil, resolveActive: false, now: 3)) // Resolve quit
    }

    func testHoldBufferNeverReturnsTheDesktopFrame() {
        var hold = HoldBuffer<String>()
        XCTAssertNil(hold.hidden())
        hold.sent("picture 1", now: 0)
        hold.stillVisible(now: 0.1)
        hold.sent("picture 2", now: 0.2)
        hold.stillVisible(now: 0.3)
        XCTAssertEqual(hold.safe, "picture 1")
        hold.stillVisible(now: 0.5) // a still picture gets confirmed without further frames
        XCTAssertEqual(hold.safe, "picture 2")
        hold.sent("desktop", now: 5) // got through just before the feed was reported hidden
        XCTAssertEqual(hold.hidden(), "picture 2")
        XCTAssertEqual(hold.hidden(), "picture 2")
    }

    func testFeedGateHoldsDuringMissionControl() {
        var gate = FeedGate()
        _ = gate.passes(feedVisible: true, resolveActive: true, now: 0)
        XCTAssertTrue(gate.passes(feedVisible: true, resolveActive: true, now: 1))
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, overlay: true, now: 2)) // draws over a visible feed
        XCTAssertFalse(gate.passes(feedVisible: false, resolveActive: true, overlay: true, now: 9)) // however long it stays
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, now: 9.5)) // still fading
        XCTAssertFalse(gate.passes(feedVisible: true, resolveActive: true, now: 9.8))
        XCTAssertTrue(gate.passes(feedVisible: true, resolveActive: true, now: 10))
    }
}
