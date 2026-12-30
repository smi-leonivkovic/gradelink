import Cocoa

/// The app icon's three wheels in a display, at menu bar size. In color while a picture is on, otherwise plain.
enum MenuBarIcon {
    static let on = draw(colored: true)
    static let off = draw(colored: false)

    private static func draw(colored: Bool) -> NSImage {
        // Drawn again for every appearance, so labelColor follows a light or dark menu bar.
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let line = (colored ? NSColor.labelColor : .black).cgColor
            context.setStrokeColor(line)
            context.setLineWidth(1.3)
            context.setLineCap(.round)
            context.addPath(CGPath(roundedRect: CGRect(x: 1.15, y: 4.15, width: 19.7, height: 12.7), cornerWidth: 2.6, cornerHeight: 2.6, transform: nil))
            context.move(to: CGPoint(x: 7.8, y: 1.4))
            context.addLine(to: CGPoint(x: 14.2, y: 1.4))
            context.strokePath()

            let radius = 2.75, offset = 1.75
            let wheels = [(90.0, CGColor(red: 1, green: 0.23, blue: 0.23, alpha: 1)), (210, CGColor(red: 0.16, green: 0.8, blue: 0.32, alpha: 1)),
                          (330, CGColor(red: 0.2, green: 0.42, blue: 1, alpha: 1))]
            // A layer of its own, so the colors add up with each other and not with the menu bar.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            if colored { context.setBlendMode(.screen) }
            for (angle, color) in wheels {
                let a = angle * .pi / 180
                let frame = CGRect(x: 11 + cos(a) * offset - radius, y: 10.1 + sin(a) * offset - radius, width: radius * 2, height: radius * 2)
                if colored {
                    context.setFillColor(color)
                    context.fillEllipse(in: frame)
                } else {
                    context.setLineWidth(0.8)
                    context.strokeEllipse(in: frame.insetBy(dx: 0.4, dy: 0.4))
                }
            }
            context.endTransparencyLayer()
            return true
        }
        image.isTemplate = !colored
        image.accessibilityDescription = "GradeLink"
        return image
    }
}
