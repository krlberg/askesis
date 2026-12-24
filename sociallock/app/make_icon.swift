// Draws the Askesis icon into an .iconset folder: a pencil drawing of Epictetus, who taught askesis (training), on a
// white paper tile (Apple's icon grid). An original drawing, stroke by stroke; the same every time it's built.
// Usage: make_icon <out.iconset> [folder]   (the folder gets Portrait.heic, the drawing alone, and Face-*.heic, the
// same drawing in other poses, so that in the app he can blink, turn his head and smile; Phone.heic,
// Tablet.heic and Laptop*.heic are laid over those. Head-*.heic are the poses he looks around with: his irises are
// left out, and Heads.json says where they go, so the app can draw them wherever he's looking)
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

/// What his face is doing.
struct Pose {
    var turn: CGFloat = 0   // radians: below 0 he turns towards you, above 0 away
    var pitch: CGFloat = 0  // radians: below 0 he looks up, above 0 down
    var iris = true
    var eyes: CGFloat = 1   // 1 open, 0 closed
    var smile: CGFloat = 0  // 0...1
    var nod: CGFloat = 0    // radians: below 0 the head tips back
    var mouth: CGFloat = 0  // 0 shut, 1 wide open
    var brow: CGFloat = 0   // how far the brows come down
    var hat: CGFloat = 0    // how high the hat jumps
    var askew: CGFloat = 0  // and how crooked it is
    var spray = false
}

/// One hand and one pencil.
final class Pencil {
    let ctx: CGContext
    let bold: CGFloat  // small icons need thicker, darker lines
    var dice = Dice(s: 1135)
    var turn: CGFloat = 0  // set while drawing the head
    var nod: CGFloat = 0
    var pitch: CGFloat = 0
    var loose = CGAffineTransform.identity  // for the hat, when it isn't sitting on the head
    var lift: CGFloat = 0  // how far the part being drawn sticks out of the face
    var ball: CGFloat = 215  // half its width
    var eyes: [(middle: P, half: CGFloat, near: Bool, lids: [P])] = []  // as they were drawn, before turning
    init(_ ctx: CGContext, bold: CGFloat) { self.ctx = ctx; self.bold = bold }

    /// Where a point of the head goes when it turns: the head is treated as a ball, seen from the front.
    func turned(_ point: P) -> P {
        let p = point.applying(loose)
        if turn == 0 && nod == 0 && pitch == 0 { return p }
        let middle: CGFloat = 480, u = max(-1, min(1, (p.x - middle) / ball))
        let near = (1 - u * u) * 190 + lift
        let x = middle + (p.x - middle) * cos(turn) + near * sin(turn)
        let lean = turn * 0.07 + nod, dx = x - 440, dy = p.y + near * sin(pitch) - 720  // and it leans a little, from the neck
        return P(x: 440 + dx * cos(lean) - dy * sin(lean), y: 720 + dx * sin(lean) + dy * cos(lean))
    }

    /// A stroke: it wobbles a little, and is thin and light at both ends.
    func stroke(_ line: [P], width: CGFloat, dark: CGFloat, wobble: CGFloat = 1.6, taper: Bool = true) {
        guard line.count > 1 else { return }
        let a = dice.next() * 6, b = dice.next() * 6, dx = dice.around(wobble), dy = dice.around(wobble)
        let q = line.enumerated().map { i, p in
            turned(P(x: p.x + dx + sin(CGFloat(i) * 0.33 + a) * wobble * 0.6, y: p.y + dy + sin(CGFloat(i) * 0.27 + b) * wobble * 0.6))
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
    func hatch(_ shape: [CGFloat], angle: CGFloat, gap: CGFloat, width: CGFloat = 3, dark: CGFloat = 0.4, sharp: Bool = false) {
        let path = CGMutablePath(); path.addLines(between: curve(pts(shape + shape.prefix(2)))); path.closeSubpath()
        let b = path.boundingBox, r = hypot(b.width, b.height) / 2, d = P(x: cos(angle), y: sin(angle))
        let edge = CGMutablePath(); edge.addLines(between: (sharp ? pts(shape) : curve(pts(shape + shape.prefix(2)))).map(turned)); edge.closeSubpath()
        ctx.saveGState(); ctx.addPath(edge); ctx.clip()
        var o = -r
        while o < r {
            let m = P(x: b.midX - d.y * o, y: b.midY + d.x * o), l = r * (0.9 + dice.next() * 0.2), bow = dice.around(5) + 5
            stroke(curve([P(x: m.x - d.x * l, y: m.y - d.y * l), P(x: m.x - d.y * bow, y: m.y + d.x * bow), P(x: m.x + d.x * l, y: m.y + d.y * l)]),
                   width: width, dark: dark * (0.75 + dice.next() * 0.4), taper: false)
            o += gap * bold * (0.75 + dice.next() * 0.5)
        }
        ctx.restoreGState()
    }
    func erase(_ v: [CGFloat], sharp: Bool = false) {
        let path = CGMutablePath(); path.addLines(between: (sharp ? pts(v) : curve(pts(v + v.prefix(2)))).map(turned)); path.closeSubpath()
        ctx.saveGState(); ctx.setBlendMode(.clear); ctx.addPath(path); ctx.fillPath(); ctx.restoreGState()
    }
}

func portrait(_ p: Pencil, small: Bool, pose: Pose = Pose()) {
    // Three-quarter view, turned to the right. Light comes from the right, so the near side is in shade.
    func random(in poly: [P], _ n: Int) -> [P] {
        let path = CGMutablePath(); path.addLines(between: poly); path.closeSubpath()
        let b = path.boundingBox; var out: [P] = []
        while out.count < n {
            let q = P(x: b.minX + p.dice.next() * b.width, y: b.minY + p.dice.next() * b.height)
            if path.contains(q) { out.append(q) }
        }
        return out
    }
    func along(_ c: [P], _ t: CGFloat) -> P {
        let x = max(0, min(1, t)) * CGFloat(c.count - 1), i = min(Int(x), c.count - 2), f = x - CGFloat(i)
        return P(x: c[i].x + (c[i + 1].x - c[i].x) * f, y: c[i].y + (c[i + 1].y - c[i].y) * f)
    }

    // the cloak
    p.contour([322, 742, 260, 768, 180, 808, 128, 876, 104, 990], width: 6)
    p.contour([652, 800, 720, 822, 796, 866, 838, 926, 852, 990], width: 5)
    if !small {
        p.hatch([318, 748, 190, 812, 120, 910, 106, 1000, 340, 1000, 306, 880], angle: 2.1, gap: 13, dark: 0.5)
        p.hatch([230, 796, 140, 870, 106, 1000, 240, 1000], angle: 0.9, gap: 14, dark: 0.4)
        p.contour([326, 746, 346, 830, 430, 920, 560, 992], width: 5, dark: 0.75, passes: 2)
        p.contour([290, 760, 304, 860, 374, 944, 460, 996], width: 4, dark: 0.6, passes: 2)
        p.contour([240, 782, 244, 880, 294, 996], width: 4, dark: 0.55, passes: 2)
        p.contour([184, 814, 174, 900, 194, 996], width: 4, dark: 0.45, passes: 2)
        p.contour([706, 818, 700, 890, 650, 992], width: 4, dark: 0.5, passes: 2)
        p.contour([764, 846, 768, 916, 744, 992], width: 4, dark: 0.45, passes: 2)
        p.hatch([708, 824, 790, 866, 836, 930, 850, 996, 760, 996, 720, 900], angle: 2.2, gap: 15, dark: 0.3)
    }
    // the neck, behind the beard
    p.contour([322, 560, 334, 630, 332, 696, 322, 746], width: 5, dark: 0.75)
    p.hatch([324, 560, 400, 600, 440, 760, 520, 880, 430, 890, 350, 810, 324, 740], angle: 2.0, gap: small ? 15 : 10, dark: 0.55)
    if !small { p.hatch([324, 560, 392, 600, 420, 730, 420, 830, 344, 780], angle: 1.0, gap: 12, dark: 0.45) }

    // everything from here on turns with the head
    p.turn = pose.turn; p.nod = pose.nod; p.pitch = pose.pitch
    p.dice = Dice(s: 71)
    // the far side of the face: forehead, eye socket, cheekbone
    p.contour([650, 286, 662, 326, 668, 372, 664, 404, 656, 428, 664, 456, 674, 486, 672, 524, 662, 564, 656, 600], width: small ? 7 : 5, dark: 0.85)
    // hair: curls around the skull
    let hair: [P] = curve(pts([656, 290, 640, 250, 596, 214, 528, 190, 446, 190, 374, 220, 320, 274, 290, 348, 286, 430, 298, 500, 318, 566,
                               352, 574, 344, 520, 334, 470, 350, 436, 384, 440, 396, 396, 416, 346, 464, 308, 536, 286, 606, 280, 656, 290]), steps: 6)
    if !small {
        p.contour([654, 288, 636, 248, 592, 212, 526, 188, 446, 188, 372, 218, 318, 274, 287, 350, 284, 430, 296, 500, 316, 566], width: 4, dark: 0.6)
        p.hatch([440, 192, 360, 232, 300, 320, 288, 430, 318, 566, 348, 570, 336, 470, 384, 436, 410, 350, 480, 296], angle: 1.15, gap: 10, dark: 0.35)
        p.contour([398, 430, 400, 386, 420, 344, 466, 308, 536, 288, 606, 282, 650, 292], width: 3, dark: 0.35, passes: 2)
    } else { p.hatch([440, 192, 360, 232, 300, 320, 288, 430, 318, 566, 348, 570, 336, 470, 384, 436, 410, 350, 480, 296], angle: 1.15, gap: 14, dark: 0.45) }
    for (i, c) in random(in: hair, small ? 30 : 360).enumerated() {
        let back = max(0, min(1, (470 - c.x) / 180)), r = (small ? 22 : 13) + p.dice.next() * 11
        let turn: CGFloat = p.dice.next() < 0.75 ? -1 : 1
        let start = atan2(c.y - 420, c.x - 480) + p.dice.around(1.1), wound: CGFloat = 2.6 + p.dice.next() * 1.6
        let spiral = (0...18).map { k -> P in
            let u = CGFloat(k) / 18, w = start + turn * u * wound, rr = r * (1 - u * 0.55)
            return P(x: c.x + cos(w) * rr, y: c.y + sin(w) * rr)
        }
        p.stroke(spiral, width: small ? 5 : 3.8, dark: 0.5 + back * 0.28 + p.dice.around(0.1))
        if !small, i % 2 == 0, back > 0.3 { p.stroke(spiral.map { P(x: $0.x + 4, y: $0.y + 4) }, width: 3.2, dark: 0.5) }
    }
    // the near ear
    p.erase([336, 456, 356, 440, 378, 450, 384, 480, 376, 512, 366, 540, 350, 546, 342, 516])
    p.contour([342, 476, 346, 450, 364, 440, 382, 454, 384, 484, 376, 510, 370, 536, 356, 548, 344, 532], width: 5, dark: 0.85)
    if !small {
        p.contour([350, 478, 360, 460, 372, 468, 370, 490, 358, 504, 357, 522], width: 3.6, dark: 0.65, passes: 2)
        p.hatch([352, 474, 368, 466, 368, 492, 356, 512], angle: 2.0, gap: 7, dark: 0.6)
    }

    // a hat, folded from a sheet of newspaper
    p.ball = 330
    p.loose = CGAffineTransform(translationX: 470, y: 300 - pose.hat * 50).rotated(by: pose.askew).translatedBy(x: -470, y: -300)
    let brim = curve(pts([236, 326, 340, 334, 470, 326, 590, 304, 698, 268]), steps: 6).flatMap { [$0.x, $0.y] }
    p.erase(brim + [670, 196, 648, 200, 452, 50, 284, 250, 260, 254], sharp: true)
    func edge(_ v: [CGFloat], width: CGFloat = 5.5, dark: CGFloat = 0.85, passes: Int = 2) {
        let c = curve(pts(v), steps: 18)
        for i in 0..<passes { p.stroke(c, width: width * (i == 0 ? 1 : 0.6), dark: dark * (i == 0 ? 1 : 0.55), wobble: i == 0 ? 0.8 : 3, taper: i > 0) }
    }
    p.hatch([284, 250, 452, 50, 468, 258], angle: 2.0, gap: small ? 17 : 13, dark: small ? 0.4 : 0.3, sharp: true)
    if !small {
        p.hatch([284, 250, 452, 50, 402, 172, 380, 258], angle: 1.1, gap: 15, dark: 0.22, sharp: true)
        // columns of print
        p.ctx.saveGState()
        let page = CGMutablePath(); page.addLines(between: pts([296, 246, 452, 64, 632, 200, 576, 230, 470, 252]).map(p.turned)); page.closeSubpath()
        p.ctx.addPath(page); p.ctx.clip()
        for (x0, x1, top, slope) in [(330, 456, 128, 0.02), (478, 634, 112, -0.2)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            for row in 0..<8 {
                let y = top + CGFloat(row) * 16.5
                let from = x0 < 460 ? max(x0, 452 - (y - 62) * 0.8) : x0, to = x0 < 460 ? x1 : min(x1, 452 + (y - 66 + 24) * 1.18)
                if to - from < 26 || y > 244 + slope * (to - 470) { continue }
                let n = Int((to - from) / 5)
                p.stroke((0...n).map { k in
                    let x = from + CGFloat(k) * 5
                    return P(x: x, y: y + (x - 470) * slope + (k % 2 == 0 ? 2.6 : -2.6) * (0.4 + p.dice.next()))
                }, width: row == 0 ? 4.4 : 2.3, dark: row == 0 ? 0.6 : 0.42, wobble: 0.6, taper: false)
            }
        }
        p.ctx.restoreGState()
        // the folded brim is in its own shade
        p.hatch([238, 324, 262, 256, 470, 262, 470, 326, 340, 334], angle: 1.35, gap: 15, dark: 0.26, sharp: true)
        edge([318, 246, 454, 84], width: 2.8, dark: 0.4)
        edge([462, 60, 471, 256], width: 3.8, dark: 0.6)
    }
    edge([284, 250, 452, 50], width: small ? 9 : 5.5); edge([452, 50, 648, 200], width: small ? 9 : 5.5)
    edge([260, 254, 370, 264, 470, 258, 576, 234, 670, 196], width: small ? 7 : 5)
    edge([236, 326, 260, 254], width: small ? 8 : 5); edge([670, 196, 698, 268], width: small ? 8 : 5)
    edge([236, 326, 340, 334, 470, 326, 590, 304, 698, 268], width: small ? 9 : 6)
    p.loose = .identity
    if !small && pose.hat == 0 {  // the shadow it casts on him
        p.hatch([340, 342, 400, 338, 500, 330, 600, 310, 652, 294, 652, 314, 560, 336, 430, 352, 342, 362], angle: 2.2, gap: 8, dark: 0.42)
    }
    p.ball = 215; p.dice = Dice(s: 72)

    // forehead
    if !small {
        for (y, a, b) in [(362, 470, 640), (383, 484, 634)] as [(CGFloat, CGFloat, CGFloat)] {
            let m = (a + b) / 2 + 22
            p.contour([a, y + 9, (a + m) / 2, y - 1, m, y + 2, (m + b) / 2, y - 3, b, y + 4], width: 3.3, dark: 0.5, passes: 2)
        }
        p.contour([572, 402, 568, 418, 573, 434], width: 3.4, dark: 0.6, passes: 2)
        p.contour([594, 400, 598, 416, 595, 430], width: 3.4, dark: 0.6, passes: 2)
        // the near temple and cheek, away from the light
        p.hatch([402, 400, 432, 390, 448, 450, 440, 520, 452, 590, 410, 560, 394, 480], angle: 2.1, gap: 10, dark: 0.5)
        p.hatch([400, 420, 424, 430, 424, 520, 430, 570, 402, 540], angle: 1.0, gap: 11, dark: 0.4)
        p.hatch([452, 520, 510, 512, 540, 540, 520, 590, 470, 596], angle: 2.25, gap: 12, dark: 0.32)
    }

    // eyes, deep under the brow: the near one full, the far one foreshortened
    func eye(_ c: P, _ w: CGFloat, near: Bool) {
        func q(_ v: [CGFloat]) -> [CGFloat] { v.enumerated().map { $0.offset % 2 == 0 ? c.x + $0.element * w : c.y + $0.element } }
        p.hatch(q([-0.95, -14, -0.4, -44, 0.6, -46, 0.98, -20, 0.5, -20, -0.5, -12]), angle: near ? 2.3 : 1.0, gap: small ? 10 : 7, width: 3.2, dark: near ? 0.62 : 0.42)
        let hairs = small ? 8 : near ? 25 : 16
        for i in 0..<hairs {
            let t = CGFloat(i) / CGFloat(hairs - 1), side: CGFloat = near ? -1 : 1  // hairs grow outwards from the nose
            let x = c.x + side * w * (-1.14 + t * 2.3), y = c.y - 36 + pose.brow - sin(t * 2.7) * 19 + p.dice.around(5) + (near ? 0 : 2)
            p.stroke(curve([P(x: x - side * 8, y: y + 10), P(x: x + side * w * 0.12, y: y - 4), P(x: x + side * w * 0.44, y: y - 4 + t * 13)]), width: small ? 7 : 4.2, dark: near ? 0.82 : 0.7)
        }
        // the lids: the upper one comes down to meet the lower one, and a smile pushes the lower one up
        let shut = 1 - pose.eyes, up = pose.smile * 6
        let upper = zip([6, -8, -13, -5, 8] as [CGFloat], [8, 17, 20, 16, 9] as [CGFloat]).map { $0 + ($1 - $0) * shut }
        p.contour(q([-0.92, upper[0], -0.46, upper[1], 0.1, upper[2], 0.6, upper[3], 0.94, upper[4]]), width: small ? 8 : 6, dark: 0.95)
        if !small {
            p.contour(q([-0.84, 8, -0.3, 18 - up, 0.3, 19 - up, 0.88, 9]), width: 3.5, dark: 0.68, passes: 2)
            p.contour(q([-0.88, -8, -0.4, -23, 0.2, -26, 0.8, -14]), width: 3.1, dark: 0.52, passes: 2)
            p.contour(q([-0.8, 30 - up, -0.2, 38 - up, 0.6, 33 - up]), width: 3, dark: 0.42 + pose.smile * 0.2, passes: 2)
            if near {
                let far = pose.smile * 0.22  // crow's feet
                p.contour(q([-1.0, 4, -1.34 - far, -4 - pose.smile * 4]), width: 3, dark: 0.42 + pose.smile * 0.2, passes: 2)
                p.contour(q([-1.0, 11, -1.38 - far, 12]), width: 3, dark: 0.42 + pose.smile * 0.2, passes: 2)
            }
        }
        let lid = CGMutablePath()  // the iris only shows between the lids
        let above = curve(pts(q([-1.2, upper[0], -0.46, upper[1] + 2, 0.1, upper[2] + 2, 0.6, upper[3] + 2, 1.2, upper[4]])))
        let below = curve(pts(q([1.2, 12, 0.3, 21 - up, -0.3, 20 - up, -1.2, 12])))
        lid.addLines(between: (above + below).map(p.turned)); lid.closeSubpath()
        p.eyes.append((c, w, near, above + below))
        guard pose.iris else { return }
        p.ctx.saveGState(); p.ctx.addPath(lid); p.ctx.clip()
        for k in 0..<(small ? 6 : 12) {
            let r = 11.5 * (1 - CGFloat(k) / 14)
            p.stroke((0...16).map { P(x: c.x + w * 0.2 + cos(CGFloat($0) / 16 * 6.4) * r * (near ? 0.95 : 0.78), y: c.y + 2 + sin(CGFloat($0) / 16 * 6.4) * r) },
                     width: 3.3, dark: 0.82, wobble: 0.4, taper: false)
        }
        p.ctx.restoreGState()
    }
    eye(P(x: 504, y: 466), 46, near: true)
    p.dice = Dice(s: 73)
    eye(P(x: 632, y: 462), 29, near: false)
    p.dice = Dice(s: 74); p.lift = 46

    // nose: its outline is on the far side, its near side is in shade
    p.contour([600, 432, 602, 458, 612, 492, 628, 524, 638, 546, 634, 562, 616, 570], width: small ? 7 : 5.5, dark: 0.88)
    p.hatch([574, 440, 600, 440, 612, 500, 630, 540, 606, 566, 570, 560, 566, 530, 578, 500], angle: 2.05, gap: small ? 11 : 8, dark: 0.45)
    p.contour([586, 574, 566, 572, 556, 558, 562, 538, 574, 530], width: 4.6, dark: 0.75, passes: 2)
    p.contour([578, 572, 592, 566, 604, 574, 618, 570], width: small ? 6 : 4.8, dark: 0.88, passes: 2)
    if !small {
        p.lift = 12
        let k = pose.smile  // the cheeks
        p.contour([552, 546, 532 - k * 9, 572 - k * 6, 518 - k * 17, 600 - k * 2], width: 3.5, dark: 0.5 + k * 0.25, passes: 2)
        p.contour([642, 552, 652 + k * 3, 572 - k * 3, 655 + k * 3, 592], width: 3.2, dark: 0.45 + k * 0.2, passes: 2)
        p.contour([436, 500 - k * 4, 462 - k * 2, 528 - k * 14, 474 + k * 12, 562 - k * 26], width: 3, dark: 0.32 + k * 0.2, passes: 2)
    }
    p.lift = 0; p.dice = Dice(s: 75)

    // the beard: from the near ear across both cheeks, gathering towards a point under the chin
    let root = curve(pts([386, 536, 420, 578, 476, 606, 536, 640, 590, 650, 630, 638, 654, 604]), steps: 8)
    let end = curve(pts([392, 700, 430, 800, 494, 872, 556, 926, 596, 916, 640, 830, 676, 706]), steps: 8)
    let strands = small ? 24 : 360
    p.ball = 260
    for i in 0..<strands {
        let u = small ? CGFloat(i) / CGFloat(strands - 1) : p.dice.next()
        let a = along(root, u), b = along(end, u)
        let from = small ? 0 : p.dice.next() * 0.68, to = min(1, from + (small ? 1 : 0.28 + p.dice.next() * 0.3))
        let lock = sin(u * 25), sway: CGFloat = 4 + p.dice.next() * 6
        let line = (0...5).map { k -> P in
            let t = from + (to - from) * CGFloat(k) / 5
            let bulge: CGFloat = sin(t * .pi) * (u - 0.5) * 34
            let wave: CGFloat = sin(t * 11 + lock * 1.5) * sway
            return P(x: a.x + (b.x - a.x) * t + bulge + wave, y: a.y + (b.y - a.y) * t)
        }
        p.stroke(curve(line, steps: 8), width: small ? 5.5 : 3.6, dark: 0.72 - u * 0.28 + lock * 0.16)
    }
    if !small {
        p.hatch([392, 560, 450, 600, 500, 740, 540, 890, 480, 850, 410, 740], angle: 1.7, gap: 10, dark: 0.45)
        for _ in 0..<40 {  // the sideburn joins hair and beard
            let y = 432 + p.dice.next() * 112, x = 394 + p.dice.around(11)
            p.stroke(curve([P(x: x, y: y), P(x: x - 6, y: y + 28), P(x: x + 3, y: y + 62)]), width: 3.4, dark: 0.68)
        }
    }
    // mouth, then the moustache
    p.ball = 215
    let m = pose.smile, wide = m * 13, corner = m * 17
    p.lift = 14
    p.erase([548 - wide, 616 - corner * 0.6, 590, 606, 646 + wide * 0.5, 612 - corner * 0.6, 640 + wide * 0.5, 640, 600, 650 + m * 4, 556 - wide, 642])
    if pose.mouth > 0 {
        let h = 8 + pose.mouth * 24, w = 25 + pose.mouth * 3, y = 630 + h * 0.75
        let round = (0...10).flatMap { k -> [CGFloat] in let a = CGFloat(k) / 10 * 2 * .pi; return [600 + cos(a) * w, y + sin(a) * h] }
        p.erase([600 - w - 8, y, 600, y - h - 8, 600 + w + 8, y, 600, y + h + 10])
        p.contour(round, width: 6, dark: 0.92)
        for angle in [0.5, 1.4, 2.3] as [CGFloat] { p.hatch(Array(round.dropLast(2)), angle: angle, gap: 5, width: 3.6, dark: 0.7) }
        p.lift = 46
        for y in [446, 460, 474] as [CGFloat] { p.contour([578, y + 4, 590, y - 3, 603, y + 2], width: 3.2, dark: 0.6, passes: 2) }  // the nose wrinkles
        p.lift = 14
    } else {
    p.contour([554 - wide, 634 - corner, 576 - wide * 0.4, 626 + m * 5, 600, 629 + m * 8, 620 + wide * 0.2, 624 + m * 8, 640 + wide * 0.5, 631 - corner], width: small ? 9 : 6.6, dark: 0.95)
    if !small {
        p.contour([570, 640 + m * 5, 598, 646 + m * 6, 626, 638 + m * 5], width: 3.4, dark: 0.45, passes: 2)
        p.hatch([574, 638 + m * 9, 626, 636 + m * 9, 618, 662 + m * 7, 586, 664 + m * 7], angle: 1.7, gap: 7, dark: 0.65)
    }
    }
    p.dice = Dice(s: 76)
    for i in 0..<(small ? 6 : 34) {
        let t = CGFloat(i) / CGFloat(small ? 5 : 33)
        p.stroke(curve([P(x: 600 - t * 4, y: 584 + t * 22), P(x: 572 - t * 6, y: 588 + t * 26), P(x: 540 + t * 6 - m * 9, y: 616 + t * 14 - m * 13), P(x: 506 + t * 24 - m * 16 + p.dice.around(9), y: 676 - t * 10 - m * 36 + p.dice.around(12))]),
                 width: small ? 5 : 3, dark: 0.62 + p.dice.around(0.1))
    }
    for i in 0..<(small ? 4 : 22) {
        let t = CGFloat(i) / CGFloat(small ? 3 : 21)
        p.stroke(curve([P(x: 606 + t * 2, y: 584 + t * 20), P(x: 626 + t * 2, y: 588 + t * 22), P(x: 646 - t * 4 + m * 3, y: 612 + t * 12 - m * 11), P(x: 662 - t * 12 + m * 5 + p.dice.around(5), y: 660 - t * 8 - m * 30 + p.dice.around(10))]),
                 width: small ? 5 : 2.9, dark: 0.48 + p.dice.around(0.1))
    }
    if pose.spray {
        p.turn = 0; p.nod = 0; p.pitch = 0; p.lift = 0
        for (k, a) in [-0.42, -0.16, 0.1, 0.36, 0.62].enumerated() {
            let from: CGFloat = k % 2 == 0 ? 168 : 150, to: CGFloat = k % 2 == 0 ? 262 : 226, o = P(x: 560, y: 610), a = CGFloat(a)
            p.stroke(curve([P(x: o.x + cos(a) * from, y: o.y + sin(a) * from), P(x: o.x + cos(a) * to, y: o.y + sin(a) * to)]), width: 6, dark: 0.75)
            let d = P(x: o.x + cos(a + 0.12) * (to + 14), y: o.y + sin(a + 0.12) * (to + 14))
            p.stroke((0...10).map { P(x: d.x + cos(CGFloat($0) * 0.63) * 5, y: d.y + sin(CGFloat($0) * 0.63) * 5) }, width: 3.6, dark: 0.7, wobble: 0.3, taper: false)
        }
    }
}

/// What he holds in the other tabs. It's drawn on its own, to lay over any face: only his head ever moves.
enum Item: String { case phone = "Phone", tablet = "Tablet", laptop = "Laptop", typing = "Laptop-typing" }

func holding(_ p: Pencil, _ item: Item) {
    p.dice = Dice(s: 90)
    func fill(_ line: [P], _ white: CGFloat = 1) {
        let path = CGMutablePath(); path.addLines(between: line.map(p.turned)); path.closeSubpath()
        p.ctx.addPath(path); p.ctx.setFillColor(rgb(0xFFFFFF, white)); p.ctx.fillPath()
    }
    func ring(_ c: P, _ rx: CGFloat, _ ry: CGFloat, from: CGFloat = 0) -> [P] {
        (0...32).map { let a = CGFloat($0) / 32 * 2 * .pi + from; return P(x: c.x + cos(a) * rx, y: c.y + sin(a) * ry) }
    }
    func box(_ r: CGRect, _ radius: CGFloat) -> [P] {
        var line: [P] = []
        for (x, y, a) in [(r.maxX - radius, r.minY + radius, -0.5), (r.maxX - radius, r.maxY - radius, 0), (r.minX + radius, r.maxY - radius, 0.5), (r.minX + radius, r.minY + radius, 1)] as [(CGFloat, CGFloat, CGFloat)] {
            for k in 0...6 { let w = (a + CGFloat(k) / 12) * .pi; line.append(P(x: x + cos(w) * radius, y: y + sin(w) * radius)) }
        }
        line.append(line[0])
        var out: [P] = []
        for i in 1..<line.count { out += curve([line[i - 1], line[i]], steps: 6) }
        return out
    }
    func outline(_ line: [P], width: CGFloat = 7, dark: CGFloat = 0.95) {
        p.stroke(line, width: width, dark: dark, wobble: 0.7, taper: false)
        p.stroke(line, width: width * 0.55, dark: dark * 0.6, wobble: 2.4)
    }
    /// A finger lying over the edge, from the hand to its tip.
    func finger(_ a: P, _ b: P, _ w: CGFloat) {
        let l = hypot(b.x - a.x, b.y - a.y), u = P(x: (b.x - a.x) / l, y: (b.y - a.y) / l), r = w / 2
        func at(_ t: CGFloat, _ side: CGFloat) -> P { P(x: a.x + u.x * t - u.y * side, y: a.y + u.y * t + u.x * side) }
        let line = curve([at(0, -r), at(l * 0.45, -r * 1.06), at(l - r * 0.9, -r * 0.94), at(l - r * 0.15, -r * 0.5), at(l, 0), at(l - r * 0.15, r * 0.5), at(l - r * 0.9, r * 0.94), at(l * 0.45, r * 1.06), at(0, r)], steps: 6)
        fill(line)
        outline(line, width: 5.5)
        p.stroke(curve([at(l * 0.5, -r * 0.5), at(l * 0.53, 0), at(l * 0.5, r * 0.45)]), width: 3, dark: 0.45)  // the joint
        p.stroke(curve([at(l * 0.12, r * 0.62), at(l * 0.5, r * 0.7), at(l * 0.85, r * 0.6)]), width: 3.4, dark: 0.35)  // its shaded side
    }
    /// A curled finger, from the knuckle to its tip.
    func bent(_ v: [P], _ w: CGFloat) {
        let c = curve(v, steps: 8), r = w / 2
        var left: [P] = [], right: [P] = []
        for i in c.indices {
            let a = c[max(i - 1, 0)], b = c[min(i + 1, c.count - 1)], l = max(1, hypot(b.x - a.x, b.y - a.y)), n = P(x: -(b.y - a.y) / l, y: (b.x - a.x) / l)
            left.append(P(x: c[i].x + n.x * r, y: c[i].y + n.y * r)); right.append(P(x: c[i].x - n.x * r, y: c[i].y - n.y * r))
        }
        let a = c[c.count - 2], b = c[c.count - 1], l = max(1, hypot(b.x - a.x, b.y - a.y))
        let line = left + [P(x: b.x + (b.x - a.x) / l * r * 0.8, y: b.y + (b.y - a.y) / l * r * 0.8)] + right.reversed()
        fill(line)
        outline(line, width: 5)
    }
    func apple(_ c: P, _ r: CGFloat) {
        let line = curve([P(x: c.x, y: c.y - r * 0.62), P(x: c.x + r * 0.5, y: c.y - r * 0.86), P(x: c.x + r * 0.98, y: c.y - r * 0.2), P(x: c.x + r * 0.62, y: c.y + r * 0.82), P(x: c.x, y: c.y + r * 0.78),
                          P(x: c.x - r * 0.62, y: c.y + r * 0.82), P(x: c.x - r * 0.98, y: c.y - r * 0.2), P(x: c.x - r * 0.5, y: c.y - r * 0.86), P(x: c.x, y: c.y - r * 0.62)], steps: 8)
        outline(line, width: 5.5, dark: 0.9)
        p.hatch(line.flatMap { [$0.x, $0.y] }, angle: 2.1, gap: 8, dark: 0.6)
        p.contour([c.x + r * 0.02, c.y - r * 0.7, c.x + r * 0.12, c.y - r * 1.1, c.x + r * 0.42, c.y - r * 1.36], width: 5, dark: 0.85, passes: 2)
    }
    switch item {
    case .phone:  // up in his hand, its back to us
        let arm = pts([742, 800, 736, 880, 716, 1010, 838, 1010, 852, 900, 850, 800])
        fill(arm)
        p.contour([740, 806, 736, 880, 716, 1010], width: 5.5, dark: 0.85)
        p.contour([852, 780, 856, 850, 850, 920, 832, 1010], width: 5.5, dark: 0.85)
        p.hatch([740, 806, 736, 880, 716, 1010, 772, 1010, 784, 900, 780, 816], angle: 2.1, gap: 11, dark: 0.42)
        p.loose = CGAffineTransform(translationX: 756, y: 690).rotated(by: 0.1).translatedBy(x: -756, y: -690)
        fill(ring(P(x: 822, y: 742), 32, 70))  // the hand behind it
        outline(Array(ring(P(x: 822, y: 742), 32, 70, from: -1.7)[0...20]), width: 5.5)
        let body = box(CGRect(x: 690, y: 540, width: 126, height: 262), 25)
        fill(body)
        p.hatch([692, 560, 730, 542, 722, 690, 706, 800, 692, 790], angle: 1.9, gap: 10, dark: 0.35)
        outline(body, width: 8)
        let bump = box(CGRect(x: 702, y: 552, width: 62, height: 62), 17)
        fill(bump); outline(bump, width: 5)
        for c in [P(x: 720, y: 570), P(x: 720, y: 597), P(x: 746, y: 583)] {
            outline(ring(c, 9.5, 9.5), width: 5, dark: 0.98)
            p.stroke(ring(c, 3.5, 3.5), width: 5, dark: 0.9, wobble: 0.3, taper: false)
        }
        for (k, tip) in [714, 706, 710, 722].enumerated() {
            let y = 698 + CGFloat(k) * 31
            finger(P(x: 832, y: y + 10), P(x: CGFloat(tip), y: y - 6), 31)
        }
        p.loose = .identity
    case .tablet:  // in front of his chest, its back to us, a hand at its side
        let arm = pts([760, 868, 752, 950, 736, 1060, 846, 1060, 850, 960, 848, 872])
        fill(arm)
        p.contour([850, 850, 854, 920, 850, 990, 842, 1060], width: 5.5, dark: 0.85)
        p.contour([764, 962, 754, 1010, 744, 1060], width: 5.5, dark: 0.85)
        p.hatch([764, 962, 754, 1010, 744, 1060, 790, 1060, 798, 990, 800, 950], angle: 2.1, gap: 11, dark: 0.42)
        p.loose = CGAffineTransform(translationX: 645, y: 812).rotated(by: 0.09).translatedBy(x: -690, y: -820)
        fill(ring(P(x: 838, y: 826), 36, 76))  // the hand behind it
        outline(Array(ring(P(x: 838, y: 826), 36, 76, from: -1.7)[0...20]), width: 5.5)
        let body = box(CGRect(x: 574, y: 660, width: 256, height: 340), 27)
        fill(body)
        p.hatch([578, 690, 660, 664, 640, 800, 600, 996, 578, 990], angle: 1.9, gap: 12, dark: 0.32)
        p.hatch([800, 664, 828, 690, 828, 780], angle: 2.0, gap: 13, dark: 0.2)
        outline(body, width: 8)
        let bump = box(CGRect(x: 592, y: 678, width: 44, height: 44), 14)
        fill(bump); outline(bump, width: 5)
        outline(ring(P(x: 614, y: 700), 10, 10), width: 5, dark: 0.98)
        p.stroke(ring(P(x: 614, y: 700), 3.5, 3.5), width: 5, dark: 0.9, wobble: 0.3, taper: false)
        apple(P(x: 696, y: 822), 32)
        for (k, tip) in [752, 742, 746, 760].enumerated() {
            let y = 780 + CGFloat(k) * 32
            finger(P(x: 846, y: y + 10), P(x: CGFloat(tip), y: y - 6), 32)
        }
        p.loose = .identity
    case .laptop, .typing:  // open in front of him, and he's at work on it; the second page is the same with other fingers down
        let deck = pts([420, 1036, 206, 984, 220, 966, 560, 918, 600, 990])
        fill(deck)
        p.contour([420, 1037, 312, 1012, 206, 984], width: 6.5, dark: 0.92)
        p.contour([420, 1024, 312, 999, 212, 973], width: 4, dark: 0.7, passes: 2)
        p.contour([212, 972, 330, 952, 460, 932], width: 5, dark: 0.8, passes: 2)
        for k in 0..<4 {  // keys
            let y = CGFloat(k) * 15
            p.stroke(curve([P(x: 300 + CGFloat(k) * 30, y: 968 + y), P(x: 448, y: 944 + y * 1.35)]), width: 3.4, dark: 0.5, wobble: 0.8, taper: false)
        }
        // the forearm, out of the cloak
        fill(pts([226, 930, 300, 914, 362, 902, 372, 962, 300, 998, 236, 1024]))
        p.contour([228, 932, 300, 914, 356, 902], width: 6, dark: 0.9)
        p.contour([238, 1022, 300, 998, 358, 966], width: 6, dark: 0.9)
        p.hatch([240, 986, 310, 962, 362, 940, 366, 964, 300, 998, 238, 1022], angle: 2.3, gap: 9, dark: 0.45)
        // the hand, over the keys
        let hand = ring(P(x: 366, y: 926), 36, 31)
        fill(hand)
        outline(Array(hand[17...31]), width: 5.5); outline(Array(hand[4...12]), width: 5.5)
        for k in 0..<4 {
            let n = CGFloat(k), up: CGFloat = (k % 2 == 0) == (item == .typing) ? 13 : 0
            bent([P(x: 386 - n * 5, y: 908 + n * 10), P(x: 418 - n * 7, y: 904 + n * 13 - up * 0.7), P(x: 432 - n * 9, y: 946 + n * 15 - up)], 21)
        }
        // the cloak over his elbow
        let cloak: [CGFloat] = [128, 872, 190, 838, 226, 880, 246, 940, 252, 1000, 232, 1048, 160, 1056, 112, 1020, 106, 940]
        fill(curve(pts(cloak + cloak.prefix(2))))
        p.contour([196, 806, 148, 846, 114, 914, 104, 980, 116, 1052], width: 5.5, dark: 0.85)
        p.contour([206, 850, 236, 908, 252, 968, 248, 1018, 226, 1050], width: 6.5, dark: 0.92)
        p.contour([176, 838, 206, 910, 214, 980, 198, 1050], width: 4.5, dark: 0.65, passes: 2)
        p.contour([146, 862, 160, 930, 162, 990, 150, 1050], width: 4.5, dark: 0.55, passes: 2)
        p.hatch([190, 846, 236, 908, 250, 980, 230, 1048, 196, 1050, 214, 970], angle: 2.1, gap: 10, dark: 0.45)
        p.hatch([118, 916, 160, 900, 162, 1000, 150, 1052, 112, 1040], angle: 1.0, gap: 14, dark: 0.3)
        // the screen, its back to us
        p.loose = CGAffineTransform(a: 340 / 446, b: -38 / 446, c: -46 / 296, d: 272 / 296, tx: 470, ty: 766)
        let lid = box(CGRect(x: 0, y: 0, width: 446, height: 296), 24)
        fill(lid)
        p.hatch([4, 30, 110, 4, 90, 140, 40, 292, 4, 280], angle: 1.9, gap: 13, dark: 0.32)
        p.hatch([4, 180, 60, 190, 130, 292, 6, 292], angle: 1.1, gap: 15, dark: 0.22)
        p.hatch([380, 4, 442, 8, 442, 120], angle: 2.0, gap: 14, dark: 0.2)
        outline(lid, width: 8)
        apple(P(x: 226, y: 146), 40)
        p.loose = .identity
        p.contour([420, 1044, 590, 1026, 764, 1006], width: 5, dark: 0.75, passes: 2)  // the hinge side of the bottom half
        p.contour([764, 1006, 768, 998], width: 5, dark: 0.75, passes: 1)
    }
}

/// The pencil layer on its own: strokes, broken up by the grain of the paper.
func drawing(_ px: Int, tile: CGPath?, pose: Pose = Pose(), only item: Item? = nil, then: (Pencil) -> Void = { _ in }) -> CGImage? {
    let small = px <= 32, cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let size = max(px, small ? px * 4 : px)
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s); ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    if let tile { ctx.addPath(tile); ctx.clip() }
    let zoom: CGFloat = small ? 1.04 : tile == nil ? 0.9 : 0.87
    ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: zoom, y: zoom); ctx.translateBy(x: small ? -478 : -482, y: small ? -432 : tile == nil ? -492 : -485)
    if let item { holding(Pencil(ctx, bold: 1), item) } else {
        let p = Pencil(ctx, bold: small ? 2.3 : px <= 64 ? 1.45 : px <= 128 ? 1.2 : 1)
        portrait(p, small: small, pose: pose)
        then(p)
    }
    if px >= 256, let d = ctx.data?.bindMemory(to: UInt8.self, capacity: size * size * 4) {
        var dice = Dice(s: 50)
        for i in 0..<(size * size) {
            let keep = 1 - pow(dice.next(), 2) * 0.62
            let paper = item == nil ? 0 : CGFloat(d[i * 4 + 3]) * (1 - keep)  // you can't look through what he holds
            for c in 0..<(item == nil ? 4 : 3) { d[i * 4 + c] = UInt8(CGFloat(d[i * 4 + c]) * keep + paper) }
        }
    }
    if tile == nil {  // on its own, the drawing fades out at the bottom, like an unfinished sketch
        ctx.setBlendMode(.destinationIn)
        let fade = CGGradient(colorsSpace: cs, colors: [rgb(0, 1), rgb(0, 1), rgb(0, 0)] as CFArray, locations: [0, 0.72, 1])!
        ctx.drawLinearGradient(fade, start: CGPoint(x: 462, y: item == nil ? 150 : item == .phone ? 700 : 990), end: CGPoint(x: 462, y: item == nil || item == .phone ? 975 : 1062), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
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
if CommandLine.arguments.count > 2 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2])
    func cut(_ px: Int, _ item: Item?) -> CGRect {
        let u = CGFloat(px) / 1024
        return CGRect(x: (150 * u).rounded(), y: (78 * u).rounded(), width: (704 * u).rounded(), height: ((item == nil || item == .phone ? 876 : 946) * u).rounded())  // the laptop hangs a little lower
    }
    func write(_ name: String, _ d: CGImage, _ quality: Double = 0.9) {
        // HEIC looks the same here and takes a fraction of the space of PNG
        guard let f = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name + ".heic") as CFURL, "public.heic" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(f, d, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(f)
    }
    func save(_ name: String, _ px: Int, _ pose: Pose, _ item: Item?) {
        if let d = drawing(px, tile: nil, pose: pose, only: item)?.cropping(to: cut(px, item)) { write(name, d) }
    }

    // Looking around: every way he can hold his head, without irises. Of a blink only the eyes are kept, to lay over it.
    let turns: [CGFloat] = (-10...4).map { CGFloat($0) * 0.05 }, pitches: [CGFloat] = (-2...2).map { CGFloat($0) * 0.07 }
    let px = 600, whole = cut(px, nil), lock = NSLock()
    var heads: [String: Any] = [:]
    DispatchQueue.concurrentPerform(iterations: turns.count * pitches.count) { n in
        let t = n % turns.count, v = n / turns.count, name = "Head-\(t)-\(v)"
        var eyes: [[String: Any]] = [], patch = CGRect.null, nose = [CGFloat]()
        /// From the drawing's own measure to a part of the picture: 0...1 across, and down in the same measure.
        func place(_ p: P) -> P {
            let u = CGFloat(px) / 1024
            return P(x: (((p.x - 482) * 0.9 + 512) * u - whole.minX) / whole.width, y: (((p.y - 492) * 0.9 + 512) * u - whole.minY) / whole.width)
        }
        func face(_ open: CGFloat, _ then: (Pencil) -> Void = { _ in }) -> CGImage? {
            drawing(px, tile: nil, pose: Pose(turn: turns[t], pitch: pitches[v], iris: false, eyes: open), then: then)?.cropping(to: whole)
        }
        func round(_ v: CGFloat) -> CGFloat { (v * 10_000).rounded() / 10_000 }
        func lids(_ p: Pencil) -> [[CGFloat]] { p.eyes.map { $0.lids.enumerated().filter { $0.offset % 5 == 0 }.flatMap { let q = place(p.turned($0.element)); return [round(q.x), round(q.y)] } } }
        let base = face(1) { p in
            for (e, l) in zip(p.eyes, lids(p)) {
                // Where the iris is when he looks straight ahead, and what a step sideways and down does to it.
                let c = P(x: e.middle.x + e.half * 0.2, y: e.middle.y + 2), o = place(p.turned(c)), r: CGFloat = e.near ? 0.95 : 0.78
                let x = place(p.turned(P(x: c.x + 11.5 * r, y: c.y))), y = place(p.turned(P(x: c.x, y: c.y + 11.5)))
                eyes.append(["at": [o.x, o.y].map(round), "x": [x.x - o.x, x.y - o.y].map(round), "y": [y.x - o.x, y.y - o.y].map(round), "room": round(e.half / 11.5 / r), "open": l])
                for q in [P(x: -1.6, y: -70), P(x: 1.4, y: -70), P(x: 1.4, y: 60), P(x: -1.6, y: 60)] {
                    let a = place(p.turned(P(x: e.middle.x + q.x * e.half, y: e.middle.y + q.y)))
                    patch = patch.union(CGRect(x: a.x * whole.width, y: a.y * whole.width, width: 0.1, height: 0.1))
                }
            }
            p.lift = 46
            let n = place(p.turned(P(x: 610, y: 525))); nose = [n.x, n.y].map(round)
            p.lift = 0
        }
        patch = patch.integral.intersection(CGRect(origin: .zero, size: whole.size))
        if let base { write(name, base, 0.6) }
        if let d = face(0.45, { p in for (i, l) in lids(p).enumerated() { eyes[i]["half"] = l } })?.cropping(to: patch) { write(name + "-half", d, 0.6) }
        if let d = face(0)?.cropping(to: patch) { write(name + "-shut", d, 0.6) }
        lock.lock(); defer { lock.unlock() }
        heads["\(t)-\(v)"] = ["patch": [patch.minX, patch.minY, patch.width, patch.height], "eyes": eyes, "nose": nose]
    }
    let facts: [String: Any] = ["turns": turns, "pitches": pitches, "size": [whole.width, whole.height], "heads": heads]
    try? JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys]).write(to: folder.appendingPathComponent("Heads.json"))

    var faces: [(String, Int, Pose, Item?)] = [("Portrait", 1100, Pose(), nil), ("Phone", 600, Pose(), .phone), ("Tablet", 600, Pose(), .tablet), ("Laptop", 600, Pose(), .laptop), ("Laptop-typing", 600, Pose(), .typing)]
    for (e, eyes) in [0, 0.45, 1].enumerated() {
        for (m, smile) in [0.5, 1].enumerated() { faces.append(("Face-smile\(m + 1)-eyes\(e)", 600, Pose(eyes: eyes, smile: smile), nil)) }
    }
    for (n, pose) in [
        Pose(turn: -0.42, eyes: 0.45, nod: -0.03, mouth: 0.2, brow: -5), Pose(turn: -0.42, eyes: 0, nod: -0.08, mouth: 0.7, brow: -9),
        Pose(turn: -0.42, eyes: 0, nod: -0.11, mouth: 1, brow: -12), Pose(turn: -0.42, eyes: 0, nod: 0.1, mouth: 0.5, brow: 9, hat: 1, askew: -0.14, spray: true),
        Pose(turn: -0.42, eyes: 0, nod: 0.06, mouth: 0.1, brow: 6, hat: 0.4, askew: 0.1), Pose(turn: -0.42, eyes: 0.45, nod: 0.02, askew: 0.05),
    ].enumerated() { faces.append(("Face-sneeze\(n + 1)", 600, pose, nil)) }
    DispatchQueue.concurrentPerform(iterations: faces.count) { save(faces[$0].0, faces[$0].1, faces[$0].2, faces[$0].3) }
}
