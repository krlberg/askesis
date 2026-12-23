// Draws the Askesis icon into an .iconset folder: a pencil drawing of Epictetus, who taught askesis (training), on a
// white paper tile (Apple's icon grid). An original drawing, stroke by stroke; the same every time it's built.
// Usage: make_icon <out.iconset> [preview.png]
import Cocoa

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Repeatable random numbers, so every build draws the same strokes.
struct Dice {
    var s: UInt64
    mutating func next() -> CGFloat {  // 0..<1
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((s >> 33) & 0xFFFFFF) / CGFloat(0x1000000)
    }
    mutating func around(_ v: CGFloat) -> CGFloat { (next() * 2 - 1) * v }
}

typealias P = CGPoint

/// Points along a smooth curve through the given ones.
func curve(_ p: [P], steps: Int = 14) -> [P] {
    guard p.count > 2 else { return (0...steps).map { let t = CGFloat($0) / CGFloat(steps); return P(x: p[0].x + (p[1].x - p[0].x) * t, y: p[0].y + (p[1].y - p[0].y) * t) } }
    var out: [P] = []
    for i in 0..<(p.count - 1) {
        let a = p[max(i - 1, 0)], b = p[i], c = p[i + 1], d = p[min(i + 2, p.count - 1)]
        for k in 0..<steps {
            let t = CGFloat(k) / CGFloat(steps), t2 = t * t, t3 = t2 * t
            func f(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
            }
            out.append(P(x: f(a.x, b.x, c.x, d.x), y: f(a.y, b.y, c.y, d.y)))
        }
    }
    return out + [p[p.count - 1]]
}

func pts(_ v: [CGFloat]) -> [P] { stride(from: 0, to: v.count - 1, by: 2).map { P(x: v[$0], y: v[$0 + 1]) } }

/// One hand and one pencil.
final class Pencil {
    let ctx: CGContext
    let bold: CGFloat  // small icons need thicker, darker lines
    var dice = Dice(s: 1135)
    init(_ ctx: CGContext, bold: CGFloat) { self.ctx = ctx; self.bold = bold }

    /// A stroke: it wobbles a little, and is thin and light at both ends.
    func stroke(_ line: [P], width: CGFloat, dark: CGFloat, wobble: CGFloat = 1.6, taper: Bool = true) {
        guard line.count > 1 else { return }
        let a = dice.next() * 6, b = dice.next() * 6, dx = dice.around(wobble), dy = dice.around(wobble)
        let q = line.enumerated().map { i, p in
            P(x: p.x + dx + sin(CGFloat(i) * 0.33 + a) * wobble * 0.6, y: p.y + dy + sin(CGFloat(i) * 0.27 + b) * wobble * 0.6)
        }
        ctx.setLineCap(.round)
        for i in 1..<q.count {
            let t = CGFloat(i) / CGFloat(q.count), press = taper ? 0.3 + 0.7 * sin(.pi * min(max(t, 0.02), 0.98)) : 1
            ctx.setStrokeColor(rgb(0x1C1C1E, min(1, dark * (0.6 + 0.4 * press))))
            ctx.setLineWidth(max(0.6, width * press * bold))
            ctx.move(to: q[i - 1]); ctx.addLine(to: q[i]); ctx.strokePath()
        }
    }
    /// A contour, gone over a few times like in a sketch.
    func contour(_ v: [CGFloat], width: CGFloat = 5, dark: CGFloat = 0.8, passes: Int = 3) {
        let c = curve(pts(v))
        for i in 0..<passes { stroke(c, width: width * (i == 0 ? 1 : 0.6), dark: dark * (i == 0 ? 1 : 0.6), wobble: i == 0 ? 1 : 3.4, taper: i > 0) }
    }
    /// Parallel strokes inside a shape.
    func hatch(_ shape: [CGFloat], angle: CGFloat, gap: CGFloat, width: CGFloat = 3, dark: CGFloat = 0.4) {
        let path = CGMutablePath(); path.addLines(between: curve(pts(shape + shape.prefix(2)))); path.closeSubpath()
        let b = path.boundingBox, r = hypot(b.width, b.height) / 2, d = P(x: cos(angle), y: sin(angle))
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        var o = -r
        while o < r {
            let m = P(x: b.midX - d.y * o, y: b.midY + d.x * o), l = r * (0.9 + dice.next() * 0.2), bow = dice.around(5) + 5
            stroke(curve([P(x: m.x - d.x * l, y: m.y - d.y * l), P(x: m.x - d.y * bow, y: m.y + d.x * bow), P(x: m.x + d.x * l, y: m.y + d.y * l)]),
                   width: width, dark: dark * (0.75 + dice.next() * 0.4), taper: false)
            o += gap * bold * (0.75 + dice.next() * 0.5)
        }
        ctx.restoreGState()
    }
    func erase(_ v: [CGFloat]) {
        let path = CGMutablePath(); path.addLines(between: curve(pts(v + v.prefix(2)))); path.closeSubpath()
        ctx.saveGState(); ctx.setBlendMode(.clear); ctx.addPath(path); ctx.fillPath(); ctx.restoreGState()
    }
}

func portrait(_ p: Pencil, small: Bool) {
    let down = CGFloat.pi / 2
    // the cloak: folds over his left shoulder
    p.contour([400, 770, 330, 788, 250, 820, 196, 880, 170, 980], width: 6)
    p.contour([624, 770, 700, 788, 776, 822, 828, 880, 856, 980], width: 6)
    p.hatch([640, 775, 760, 812, 830, 880, 860, 990, 560, 990, 600, 880], angle: 2.2, gap: 13, dark: 0.5)
    if !small {
        p.hatch([690, 800, 790, 840, 850, 940, 850, 990, 720, 990], angle: 0.9, gap: 14, dark: 0.4)
        p.hatch([372, 785, 300, 806, 268, 880, 262, 990, 330, 990, 340, 880], angle: 1.2, gap: 14, dark: 0.35)
        p.contour([380, 780, 322, 840, 300, 910, 300, 990], width: 4, dark: 0.6, passes: 2)
        p.contour([346, 800, 280, 850, 250, 920, 244, 990], width: 4, dark: 0.5, passes: 2)
        p.contour([672, 784, 640, 860, 560, 930, 440, 985], width: 5, dark: 0.7, passes: 2)
        p.contour([724, 802, 700, 890, 640, 950, 560, 990], width: 4, dark: 0.6, passes: 2)
    }

    // hair: curls around the head, then strands inside them
    let hair: [CGFloat] = [350, 560, 326, 520, 318, 478, 292, 440, 296, 388, 318, 352, 326, 300, 360, 264, 404, 246, 446, 212, 512, 204, 578, 212, 622, 246, 664, 264, 700, 300, 706, 352, 728, 388, 732, 440, 706, 478, 698, 520, 674, 560]
    p.erase(hair)
    let curls = small ? 15 : 46
    for ring in 0..<(small ? 1 : 3) {
        for i in 0..<curls {
            let t = CGFloat(i) / CGFloat(curls - 1), a = .pi * (1.12 * t - 1.06)
            let grow = 1 - CGFloat(ring) * 0.115
            let c = P(x: 512 + cos(a) * 184 * grow + p.dice.around(7), y: 402 + sin(a) * 168 * grow + p.dice.around(7) + (abs(cos(a)) > 0.93 ? 24 : 0))
            let r = (small ? 30 : 21) + p.dice.next() * 9, turn: CGFloat = cos(a) < 0 ? -1 : 1, start = a + p.dice.around(0.8)
            let spiral = (0...22).map { k -> P in
                let u = CGFloat(k) / 22, w = start + turn * u * 5.2, rr = r * (1 - u * 0.72)
                return P(x: c.x + cos(w) * rr, y: c.y + sin(w) * rr)
            }
            p.stroke(spiral, width: small ? 5 : 4.2, dark: (cos(a) > 0.1 ? 0.88 : 0.62) - CGFloat(ring) * 0.06)
            if !small, cos(a) > 0 || i % 3 == 0 { p.stroke(spiral.map { P(x: $0.x + 5, y: $0.y + 5) }, width: 3.4, dark: 0.5) }
        }
    }
    if !small { p.hatch([610, 262, 690, 300, 712, 380, 716, 460, 690, 545, 656, 560, 664, 420, 640, 330], angle: 1.9, gap: 10, dark: 0.45) }

    // the face
    let face: [CGFloat] = [372, 560, 366, 470, 374, 390, 410, 330, 460, 304, 512, 298, 564, 304, 614, 330, 650, 390, 658, 470, 652, 560, 600, 640, 512, 660, 424, 640]
    p.erase(face)
    p.contour([367, 470, 374, 392, 410, 332, 460, 306, 512, 299, 564, 305, 614, 331, 650, 390, 657, 470], width: 3.4, dark: 0.45, passes: 2)
    // light comes from the left
    p.hatch([596, 330, 640, 370, 658, 460, 654, 570, 600, 600, 606, 520, 618, 440, 606, 380], angle: 2.1, gap: small ? 14 : 10, dark: 0.5)
    if !small {
        p.hatch([628, 370, 656, 440, 655, 570, 630, 590, 634, 470], angle: 1.0, gap: 10, dark: 0.45)
        p.hatch([376, 400, 392, 440, 392, 540, 378, 560, 368, 480], angle: 2.1, gap: 12, dark: 0.3)
        p.hatch([402, 520, 440, 506, 470, 530, 462, 562, 416, 566], angle: 2.3, gap: 15, dark: 0.22)
        for (y, w) in [(344, 66), (366, 82), (389, 70)] as [(CGFloat, CGFloat)] {
            p.contour([512 - w, y + 7, 512 - w / 2, y - 2, 512, y + 2, 512 + w / 2, y - 2, 512 + w, y + 7], width: 3.4, dark: 0.5, passes: 2)
        }
        p.contour([500, 404, 497, 420, 500, 436], width: 3.4, dark: 0.6, passes: 2)
        p.contour([526, 404, 529, 420, 526, 436], width: 3.4, dark: 0.6, passes: 2)
    }
    // eyes: deep under the brow
    for side in [-1, 1] as [CGFloat] {
        func m(_ v: [CGFloat]) -> [CGFloat] { v.enumerated().map { $0.offset % 2 == 0 ? 512 + side * $0.element : $0.element } }
        p.hatch(m([22, 446, 60, 432, 112, 440, 116, 466, 70, 462, 26, 480]), angle: down + side * 0.7, gap: small ? 9 : 7, width: 3.2, dark: side > 0 ? 0.7 : 0.5)
        let hairs = small ? 9 : 26
        for i in 0..<hairs {  // brows
            let t = CGFloat(i) / CGFloat(hairs - 1), x = 20 + t * 102, y = 438 - sin(t * 2.7) * 17 + p.dice.around(5)
            p.stroke(curve(pts(m([x - 8, y + 11, x + 8, y - 3, x + 27, y - 4 + t * 12]))), width: small ? 7 : 4, dark: side > 0 ? 0.78 : 0.62)
        }
        p.contour(m([32, 486, 52, 474, 76, 471, 98, 478, 112, 490]), width: small ? 8 : 6, dark: 0.95)
        if !small {
            p.contour(m([36, 486, 58, 497, 82, 497, 106, 487]), width: 3.6, dark: 0.7, passes: 2)
            p.contour(m([36, 508, 62, 518, 92, 512]), width: 3, dark: 0.45, passes: 2)
            p.contour(m([112, 482, 126, 490]), width: 3, dark: 0.45, passes: 2)
            p.contour(m([113, 474, 129, 474]), width: 3, dark: 0.45, passes: 2)
        }
        p.contour(m([36, 474, 56, 460, 80, 458, 104, 467, 116, 480]), width: small ? 3 : 3.2, dark: 0.55, passes: small ? 1 : 2)
        let lid = CGMutablePath(); lid.addRect(CGRect(x: 300, y: 473, width: 424, height: 60))
        p.ctx.saveGState(); p.ctx.addPath(lid); p.ctx.clip()
        let c = P(x: 512 + side * 70, y: 481)
        for k in 0..<(small ? 6 : 12) {
            let r = (small ? 11 : 11) * (1 - CGFloat(k) / 14)
            p.stroke((0...16).map { P(x: c.x + cos(CGFloat($0) / 16 * 6.4) * r, y: c.y + sin(CGFloat($0) / 16 * 6.4) * r) }, width: 3.4, dark: 0.8, wobble: 0.5, taper: false)
        }
        p.ctx.restoreGState()
    }
    // nose
    p.contour([534, 444, 535, 490, 544, 530, 556, 552, 548, 572, 530, 574], width: small ? 7 : 5, dark: 0.8)
    p.hatch([534, 450, 536, 500, 556, 552, 548, 574, 514, 576, 520, 520], angle: 2.0, gap: small ? 11 : 8, dark: 0.5)
    if !small {
        p.contour([494, 574, 478, 570, 470, 556, 478, 540], width: 4, dark: 0.65, passes: 2)
        p.contour([492, 574, 512, 582, 532, 574], width: 4.5, dark: 0.8, passes: 2)
        p.contour([462, 548, 440, 572, 428, 594], width: 3.4, dark: 0.45, passes: 2)
        p.contour([566, 548, 586, 572, 598, 594], width: 3.4, dark: 0.55, passes: 2)
    }

    // the beard: long wavy strands that gather towards the tip
    p.erase([366, 530, 384, 572, 430, 596, 480, 590, 512, 588, 544, 590, 594, 596, 640, 572, 658, 530, 676, 620, 662, 710, 634, 780, 584, 850, 512, 902, 440, 850, 390, 780, 362, 710, 348, 620])
    let strands = small ? 24 : 330
    for i in 0..<strands {
        let u = small ? CGFloat(i) / CGFloat(strands - 1) * 2 - 1 : p.dice.around(1), edge = abs(u)
        // rows from the cheeks down, so it's hair all the way and not one long curtain
        let row = small ? 0 : p.dice.next()
        let top: CGFloat = 646 - pow(edge, 1.6) * 122
        let bottom: CGFloat = 900 - pow(edge, 1.7) * 176 + p.dice.around(14)
        let y0 = top + (bottom - top) * row * 0.62, y1 = min(bottom, y0 + (small ? 400 : 110 + p.dice.next() * 90))
        guard y1 - y0 > 34 else { continue }
        func wide(_ y: CGFloat) -> CGFloat { let v = max(0, (y - 600) / 300); return 156 - 74 * v * v }
        let lock = sin(u * 17 + 0.6), sway: CGFloat = 5 + p.dice.next() * 6
        let line = (0...5).map { k -> P in
            let y = y0 + (y1 - y0) * CGFloat(k) / 5
            let wave: CGFloat = sin(y * 0.034 + lock * 1.6) * sway
            return P(x: 512 + u * wide(y) + wave, y: y)
        }
        let light: CGFloat = u > 0.1 ? 0.66 : 0.4
        p.stroke(curve(line, steps: 8), width: small ? 5.5 : 3.6, dark: light + lock * 0.16 + (u > 0.6 ? 0.1 : 0))
    }
    if !small {
        p.hatch([590, 640, 660, 560, 670, 660, 640, 760, 590, 830, 560, 860, 580, 740], angle: 1.95, gap: 10, dark: 0.42)
        for side in [-1, 1] as [CGFloat] {  // sideburns join the hair to the beard
            for _ in 0..<26 {
                let y = 446 + p.dice.next() * 90, x = 150 + p.dice.around(11)
                p.stroke(curve([P(x: 512 + side * x, y: y), P(x: 512 + side * (x + 9), y: y + 34), P(x: 512 + side * (x + 1), y: y + 74)]), width: 3.6, dark: side > 0 ? 0.74 : 0.5)
            }
        }
    }
    // mouth and moustache
    p.erase([404, 640, 440, 594, 490, 580, 512, 588, 534, 580, 584, 594, 620, 640, 560, 634, 512, 622, 464, 634])
    p.contour([474, 646, 494, 641, 512, 645, 530, 641, 550, 646], width: small ? 10 : 7.5, dark: 0.95)
    if !small { p.hatch([484, 654, 540, 654, 530, 678, 494, 678], angle: 1.7, gap: 7, dark: 0.7) }
    for side in [-1, 1] as [CGFloat] {
        let n = small ? 5 : 30
        for i in 0..<n {
            let t = CGFloat(i) / CGFloat(n - 1)
            let v = [4 + t * 6, 588 + t * 26, 40 + t * 8, 586 + t * 34 + p.dice.around(3), 84 - t * 14, 612 + t * 22, 124 - t * 40 + p.dice.around(10), 672 - t * 4 + p.dice.around(14)]
            p.stroke(curve(pts(v.enumerated().map { $0.offset % 2 == 0 ? 512 + side * $0.element : $0.element })), width: small ? 5 : 2.8, dark: side > 0 ? 0.66 : 0.42)
        }
    }
}

/// The pencil layer on its own: strokes, broken up by the grain of the paper.
func drawing(_ px: Int, tile: CGPath) -> CGImage? {
    let small = px <= 32, cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let size = max(px, small ? px * 4 : px)
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s); ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    ctx.addPath(tile); ctx.clip()
    let zoom: CGFloat = small ? 1.24 : 1.06
    ctx.translateBy(x: 512, y: small ? 540 : 520); ctx.scaleBy(x: zoom, y: zoom); ctx.translateBy(x: -512, y: -550)
    portrait(Pencil(ctx, bold: small ? 2.3 : px <= 64 ? 1.45 : px <= 128 ? 1.2 : 1), small: small)
    if px >= 256, let d = ctx.data?.bindMemory(to: UInt8.self, capacity: size * size * 4) {
        var dice = Dice(s: 50)
        for i in 0..<(size * size) {
            let keep = 1 - pow(dice.next(), 2) * 0.62
            for c in 0..<4 { d[i * 4 + c] = UInt8(CGFloat(d[i * 4 + c]) * keep) }
        }
    }
    return ctx.makeImage()
}

func draw(_ px: Int) -> Data? {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let s = CGFloat(px) / 1024, tile = continuous(CGRect(x: 100, y: 100, width: 824, height: 824), radius: 185)
    ctx.saveGState()
    ctx.scaleBy(x: s, y: s); ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 22 * s, color: rgb(0x000000, 0.28))  // shadows ignore the flip
    ctx.addPath(tile); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile); ctx.clip()
    let paper = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF), rgb(0xE9E9EB)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(paper, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    ctx.addPath(tile); ctx.setStrokeColor(rgb(0x000000, 0.12)); ctx.setLineWidth(4); ctx.strokePath()
    ctx.restoreGState()
    guard let pencil = drawing(px, tile: tile) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(pencil, in: CGRect(x: 0, y: 0, width: px, height: px))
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
