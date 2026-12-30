import CoreGraphics

extension StreamFormat {
    /// The part of the feed this format shows: the largest one of its shape, from the middle.
    /// A 1920 x 1920 feed gives 1080 x 1920 or 1920 x 1080. Resolve centers the timeline, so nothing is cut off.
    public func crop(of feed: CGRect) -> CGRect {
        let shape = size()
        let factor = min(feed.width / Double(shape.width), feed.height / Double(shape.height))
        let width = (Double(shape.width) * factor).rounded(.down), height = (Double(shape.height) * factor).rounded(.down)
        return CGRect(x: (feed.midX - width / 2).rounded(.down), y: (feed.midY - height / 2).rounded(.down), width: width, height: height)
    }
}

/// Places for the picture window. Coordinates have their origin at the bottom left, as in AppKit.
public enum WindowLayout: String, CaseIterable, Sendable {
    case topLeft, topRight, bottomLeft, bottomRight, left, right, center

    /// Let go this close to an edge, the window goes there.
    static let snapDistance = 48.0

    public var title: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        case .left: "Left Side"
        case .right: "Right Side"
        case .center: "Center"
        }
    }

    public var symbol: String {
        switch self {
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .left: "rectangle.lefthalf.inset.filled"
        case .right: "rectangle.righthalf.inset.filled"
        case .center: "rectangle.center.inset.filled"
        }
    }

    /// Corners are small, sides use the full height or half the width, center is large. `aspect` keeps its shape.
    public func frame(aspect: CGSize, in screen: CGRect) -> CGRect {
        let area = screen
        let share: CGSize = switch self {
        case .topLeft, .topRight, .bottomLeft, .bottomRight: CGSize(width: 0.35, height: 0.5)
        case .left, .right: CGSize(width: 0.5, height: 1)
        case .center: CGSize(width: 0.85, height: 0.9)
        }
        let factor = min(area.width * share.width / aspect.width, area.height * share.height / aspect.height)
        let size = CGSize(width: (aspect.width * factor).rounded(), height: (aspect.height * factor).rounded())
        let x: CGFloat = switch self {
        case .topLeft, .bottomLeft, .left: area.minX
        case .topRight, .bottomRight, .right: area.maxX - size.width
        case .center: (area.midX - size.width / 2).rounded()
        }
        let y: CGFloat = switch self {
        case .topLeft, .topRight: area.maxY - size.height
        case .bottomLeft, .bottomRight: area.minY
        case .left, .right, .center: (area.midY - size.height / 2).rounded()
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// The largest picture of this shape inside `frame`, at its top left, where a window stays while it is resized.
    public static func trimmed(_ frame: CGRect, to aspect: CGSize) -> CGRect {
        let factor = min(frame.width / aspect.width, frame.height / aspect.height)
        let size = CGSize(width: (aspect.width * factor).rounded(), height: (aspect.height * factor).rounded())
        return CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
    }

    /// After resizing by hand: nearly as high or as wide as the screen becomes exactly that, never more.
    public static func filled(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let factor = min(screen.width / frame.width, screen.height / frame.height)
        let size = CGSize(width: (frame.width * factor).rounded(.down), height: (frame.height * factor).rounded(.down))
        guard min(screen.width - frame.width, screen.height - frame.height) <= snapDistance else { return frame }
        return CGRect(x: min(max(frame.minX, screen.minX), screen.maxX - size.width), y: min(max(frame.maxY - size.height, screen.minY), screen.maxY - size.height),
                      width: size.width, height: size.height)
    }

    /// Where a dragged window goes when it is let go: onto an edge that is near or that it hangs over, else it stays.
    public static func snapped(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let area = screen
        func snap(_ low: CGFloat, _ length: CGFloat, _ from: CGFloat, _ to: CGFloat) -> CGFloat {
            let toLow = low - from, toHigh = to - (low + length)
            // Near both edges it nearly fills the screen: the closer one wins.
            if min(toLow, toHigh) > snapDistance { return low }
            return toLow <= toHigh ? from : to - length
        }
        return CGRect(x: snap(frame.minX, frame.width, area.minX, area.maxX), y: snap(frame.minY, frame.height, area.minY, area.maxY),
                      width: frame.width, height: frame.height)
    }
}
