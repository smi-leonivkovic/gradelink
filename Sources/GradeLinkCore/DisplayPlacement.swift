import CoreGraphics

/// Where the GradeLink display sits next to the real ones.
public enum DisplayPlacement {
    /// A spot that touches the other displays at a corner only, so neither the pointer nor a dragged window slides onto it.
    /// Origin at the top left, as in CoreGraphics. nil when there is none.
    public static func corner(for size: CGSize, beside displays: [CGRect]) -> CGPoint? {
        let spots = displays.flatMap { d in
            [CGPoint(x: d.minX - size.width, y: d.maxY), CGPoint(x: d.maxX, y: d.maxY),
             CGPoint(x: d.minX - size.width, y: d.minY - size.height), CGPoint(x: d.maxX, y: d.minY - size.height)]
        }
        return spots.first { isCorner(CGRect(origin: $0, size: size), beside: displays) }
    }

    /// Resolve never moves its feed window once it has one, so the display goes under it. nil when it fits nowhere without covering a real display,
    /// for example because the feed is on one of those.
    public static func under(feed: CGRect, size: CGSize, beside displays: [CGRect]) -> CGPoint? {
        guard feed.width <= size.width, feed.height <= size.height else { return nil }
        let spots = [feed.maxX - size.width, feed.minX].flatMap { x in [feed.minY, feed.maxY - size.height].map { CGPoint(x: x, y: $0) } }
        return spots.first { spot in
            displays.allSatisfy { $0.intersection(CGRect(origin: spot, size: size)).isEmpty }
        }
    }

    /// Whether `frame` overlaps no display and shares no edge with one.
    public static func isCorner(_ frame: CGRect, beside displays: [CGRect]) -> Bool {
        displays.allSatisfy { d in
            let width = min(frame.maxX, d.maxX) - max(frame.minX, d.minX), height = min(frame.maxY, d.maxY) - max(frame.minY, d.minY)
            // Overlap needs both above 0, a shared edge one above 0 and the other exactly 0.
            return width < 0 || height < 0 || (width == 0 && height == 0)
        }
    }

    /// The place on a real screen for a window that strayed: same distance from the corner, but fully inside and never larger.
    public static func rescued(_ window: CGRect, from display: CGRect, to area: CGRect) -> CGRect {
        let width = min(window.width, area.width), height = min(window.height, area.height)
        let x = area.minX + max(window.minX - display.minX, 0), y = area.minY + max(window.minY - display.minY, 0)
        return CGRect(x: min(x, area.maxX - width), y: min(y, area.maxY - height), width: width, height: height)
    }
}
