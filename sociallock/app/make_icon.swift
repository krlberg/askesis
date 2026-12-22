// Draws the Askesis icon into an .iconset folder: a white hourglass on an indigo rounded square (Apple's
// icon grid). Time, given back to you.
// Usage: make_icon <out.iconset> [preview.png]
import Cocoa

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// The tile shape: a rounded square on Apple's icon grid.
func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func draw(_ px: Int) -> Data? {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)
    ctx.translateBy(x: 0, y: 1024)  // work in top-left coordinates
    ctx.scaleBy(x: 1, y: -1)

    // The tile: Apple's icon grid (824 pt body, continuous corners), indigo, lighter at the top.
    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tile = continuous(tileRect, radius: 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 22, color: rgb(0x000000, 0.22))
    ctx.addPath(tile); ctx.setFillColor(rgb(0x4B49C6)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let body = CGGradient(colorsSpace: cs, colors: [rgb(0x6F6DE6), rgb(0x3634A3)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(body, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 520), options: [])
    ctx.restoreGState()

    // The glyph: one white hourglass. Time, given back.
    let white = rgb(0xFFFFFF)
    let small = px <= 32
    let w: CGFloat = small ? 400 : 340, top: CGFloat = small ? 250 : 270, bottom: CGFloat = small ? 774 : 754
    let mid: CGFloat = 512, neck: CGFloat = small ? 34 : 26, bar: CGFloat = small ? 50 : 40
    ctx.setFillColor(white)
    // top and bottom bars
    ctx.addPath(CGPath(roundedRect: CGRect(x: 512 - w / 2 - 30, y: top - bar, width: w + 60, height: bar),
                       cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 512 - w / 2 - 30, y: bottom, width: w + 60, height: bar),
                       cornerWidth: bar / 2, cornerHeight: bar / 2, transform: nil))
    ctx.fillPath()
    // the glass: an outline that pinches at the middle
    let glass = CGMutablePath()
    glass.move(to: CGPoint(x: 512 - w / 2, y: top + 8))
    glass.addLine(to: CGPoint(x: 512 + w / 2, y: top + 8))
    glass.addCurve(to: CGPoint(x: 512 + neck, y: mid), control1: CGPoint(x: 512 + w / 2, y: top + 150), control2: CGPoint(x: 512 + neck, y: mid - 70))
    glass.addCurve(to: CGPoint(x: 512 + w / 2, y: bottom - 8), control1: CGPoint(x: 512 + neck, y: mid + 70), control2: CGPoint(x: 512 + w / 2, y: bottom - 150))
    glass.addLine(to: CGPoint(x: 512 - w / 2, y: bottom - 8))
    glass.addCurve(to: CGPoint(x: 512 - neck, y: mid), control1: CGPoint(x: 512 - w / 2, y: bottom - 150), control2: CGPoint(x: 512 - neck, y: mid + 70))
    glass.addCurve(to: CGPoint(x: 512 - w / 2, y: top + 8), control1: CGPoint(x: 512 - neck, y: mid - 70), control2: CGPoint(x: 512 - w / 2, y: top + 150))
    glass.closeSubpath()
    ctx.addPath(glass)
    ctx.setStrokeColor(white); ctx.setLineWidth(small ? 40 : 30); ctx.setLineJoin(.round); ctx.strokePath()
    if !small {
        // sand: mostly settled at the bottom, a little still in the top
        ctx.saveGState()
        ctx.addPath(glass); ctx.clip()
        ctx.setFillColor(rgb(0xFFFFFF, 1))
        let pile = CGMutablePath()
        pile.move(to: CGPoint(x: 512 - w / 2, y: bottom))
        pile.addQuadCurve(to: CGPoint(x: 512 + w / 2, y: bottom), control: CGPoint(x: 512, y: bottom - 230))
        pile.closeSubpath()
        ctx.addPath(pile); ctx.fillPath()
        ctx.fill(CGRect(x: 512 - w / 2, y: top + 95, width: w, height: 70))
        ctx.fill(CGRect(x: 512 - 5, y: mid - 10, width: 10, height: 120))
        ctx.restoreGState()
    }

    guard let img = ctx.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
}

/// A rounded square with continuous (squircle-like) corners, like Apple's icon shape.
func continuous(_ r: CGRect, radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let k: CGFloat = 1.28, c = radius * k
    let x0 = r.minX, y0 = r.minY, x1 = r.maxX, y1 = r.maxY
    p.move(to: CGPoint(x: x0 + c, y: y0))
    p.addLine(to: CGPoint(x: x1 - c, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: y0 + c), control1: CGPoint(x: x1 - c * 0.3, y: y0), control2: CGPoint(x: x1, y: y0 + c * 0.3))
    p.addLine(to: CGPoint(x: x1, y: y1 - c))
    p.addCurve(to: CGPoint(x: x1 - c, y: y1), control1: CGPoint(x: x1, y: y1 - c * 0.3), control2: CGPoint(x: x1 - c * 0.3, y: y1))
    p.addLine(to: CGPoint(x: x0 + c, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: y1 - c), control1: CGPoint(x: x0 + c * 0.3, y: y1), control2: CGPoint(x: x0, y: y1 - c * 0.3))
    p.addLine(to: CGPoint(x: x0, y: y0 + c))
    p.addCurve(to: CGPoint(x: x0 + c, y: y0), control1: CGPoint(x: x0, y: y0 + c * 0.3), control2: CGPoint(x: x0 + c * 0.3, y: y0))
    p.closeSubpath()
    return p
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try? draw(px)?.write(to: out.appendingPathComponent("icon_\(name).png"))
}
if CommandLine.arguments.count > 2 { try? draw(1024)?.write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
