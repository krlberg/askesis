// Draws the Askesis icon into an .iconset folder: a marble bust of Epictetus, who taught askesis (training), on an
// indigo rounded square (Apple's icon grid). An original drawing.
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

let portrait = """
<path d="M170 980 C190 810 300 752 420 730 L604 730 C724 752 834 810 854 980 Z" fill="#C3C6E3"/>
<path d="M400 734 C330 800 316 880 326 980 L226 980 C220 860 280 778 370 740 Z" fill="#9EA2CC"/>
<path d="M622 733 C580 820 470 880 326 916 L326 980 L450 980 C600 920 690 840 706 758 Z" fill="#9EA2CC"/>
<path d="M330 470 C290 440 296 380 322 356 C318 300 360 256 404 252 C430 212 480 204 512 214 C544 204 594 212 620 252 C664 256 706 300 702 356 C728 380 734 440 694 470 C704 520 690 560 670 580 L354 580 C334 560 320 520 330 470 Z" fill="#CDD0E9"/>
<path d="M512 214 C544 204 594 212 620 252 C664 256 706 300 702 356 C728 380 734 440 694 470 C704 520 690 560 670 580 L512 580 Z" fill="#B4B8DA"/>
<path d="M372 420 C372 330 440 296 512 296 C584 296 652 330 652 420 L648 600 L376 600 Z" fill="#FFFFFF"/>
<path d="M512 296 C584 296 652 330 652 420 L648 600 L512 600 Z" fill="#E4E6F4"/>
<path d="M366 516 C380 556 408 584 440 580 C470 566 494 566 512 580 C530 566 554 566 584 580 C616 584 644 556 658 516 C692 590 688 680 654 740 C650 778 622 800 606 812 C590 848 548 862 512 892 C476 862 434 848 418 812 C402 800 374 778 370 740 C336 680 332 590 366 516 Z" fill="#CDD0E9"/>
<path d="M512 580 C530 566 554 566 584 580 C616 584 644 556 658 516 C692 590 688 680 654 740 C650 778 622 800 606 812 C590 848 548 862 512 892 Z" fill="#B4B8DA"/>
<path d="M512 576 C478 552 432 572 396 632 C440 640 488 636 512 612 Z" fill="#FFFFFF"/>
<path d="M512 576 C546 552 592 572 628 632 C584 640 536 636 512 612 Z" fill="#E4E6F4"/>
<path d="M476 648 Q512 634 548 648 Q512 662 476 648 Z" fill="#5A5CA8"/>
%LINES%
<path d="M398 424 Q442 404 494 440 L490 460 Q442 430 398 444 Z M530 440 Q582 404 626 424 L626 444 Q582 430 534 460 Z" fill="#5A5CA8"/>
<path d="M412 480 Q446 456 482 482 Q446 500 412 480 Z M542 482 Q578 456 612 480 Q578 500 542 482 Z" fill="#9EA2CC"/>
<path d="M412 480 Q446 456 482 482" fill="none" stroke="#5A5CA8" stroke-width="9" stroke-linecap="round"/><path d="M542 482 Q578 456 612 480" fill="none" stroke="#5A5CA8" stroke-width="9" stroke-linecap="round"/>
<path d="M512 440 L512 572 C542 572 562 558 552 538 C538 512 530 474 532 444 Z" fill="#B4B8DA"/>
"""

/// Beard and forehead lines.
let lines = """
<g fill="none" stroke="#8D91C2" stroke-width="12" stroke-linecap="round">
<path d="M430 672 C424 720 440 764 452 800"/><path d="M594 672 C600 720 584 764 572 800"/><path d="M512 690 L512 838"/><path d="M382 630 C378 680 388 716 402 746"/><path d="M642 630 C646 680 636 716 622 746"/><path d="M472 690 C468 736 476 776 484 806"/><path d="M552 690 C556 736 548 776 540 806"/>
<path d="M444 350 Q512 334 580 350" stroke="#C2C5E0"/><path d="M458 382 Q512 370 566 382" stroke="#C2C5E0"/></g>
"""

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
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 22 * s,  // shadows ignore the scale and flip above
                  color: rgb(0x000000, 0.22))
    ctx.addPath(tile); ctx.setFillColor(rgb(0x4B49C6)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let body = CGGradient(colorsSpace: cs, colors: [rgb(0x6F6DE6), rgb(0x3634A3)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(body, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 520), options: [])
    ctx.restoreGState()

    // The portrait. Small sizes come closer and drop the fine lines.
    let small = px <= 32
    let zoom: CGFloat = small ? 1.3 : 1.13
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    ctx.translateBy(x: 512, y: small ? 560 : 540); ctx.scaleBy(x: zoom, y: zoom); ctx.translateBy(x: -512, y: -548)
    let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 1024 1024\" width=\"1024\" height=\"1024\">"
        + portrait.replacingOccurrences(of: "%LINES%", with: small ? "" : lines) + "</svg>"
    guard let bust = NSImage(data: Data(svg.utf8)) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    bust.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    NSGraphicsContext.restoreGraphicsState()
    ctx.restoreGState()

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
