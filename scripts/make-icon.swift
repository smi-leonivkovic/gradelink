// Draws the app icon: three additive color wheels on a dark rounded square.
// Usage: swift scripts/make-icon.swift <out.png> (1024 x 1024). scripts/build-app.sh turns it into AppIcon.icns.
import AppKit

let size = 1024.0
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"
let space = CGColorSpace(name: CGColorSpace.displayP3)!
guard let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("no context") }

// macOS icon grid: 824 pt body centered on 1024, corner radius about 185.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.45))
ctx.addPath(shape)
ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()
let background = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1),
                                                          CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Three wheels, additive: where all overlap the light adds up to white.
let center = CGPoint(x: 512, y: 500), offset = 118.0, radius = 228.0
let wheels: [(angle: Double, color: CGColor)] = [
    (90, CGColor(red: 1, green: 0.1, blue: 0.12, alpha: 1)),
    (210, CGColor(red: 0.05, green: 0.9, blue: 0.25, alpha: 1)),
    (330, CGColor(red: 0.1, green: 0.3, blue: 1, alpha: 1)),
]
ctx.setBlendMode(.plusLighter)
for wheel in wheels {
    let a = wheel.angle * .pi / 180
    let c = CGPoint(x: center.x + cos(a) * offset, y: center.y + sin(a) * offset)
    // Lit from the top left, so each wheel reads as a ball.
    let lit = CGPoint(x: c.x - radius * 0.3, y: c.y + radius * 0.3)
    let ball = CGGradient(colorsSpace: space, colors: [wheel.color, wheel.color.copy(alpha: 0.8)!, wheel.color.copy(alpha: 0.55)!] as CFArray,
                          locations: [0, 0.75, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
    ctx.clip()
    ctx.drawRadialGradient(ball, startCenter: lit, startRadius: 0, endCenter: c, endRadius: radius, options: [.drawsAfterEndLocation])
    ctx.restoreGState()
}
ctx.setBlendMode(.normal)

// A thin ring around the wheels, like the rim of a grading ball.
ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
ctx.setLineWidth(10)
ctx.strokeEllipse(in: CGRect(x: center.x - 372, y: center.y - 372, width: 744, height: 744))

// Top sheen.
let sheen = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.06), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
ctx.restoreGState()

guard let image = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { fatalError("no image") }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("could not write \(out)") }
