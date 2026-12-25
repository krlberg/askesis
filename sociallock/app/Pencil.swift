// Askesis: the pencil. Everything on screen is drawn on white paper with one graphite pencil: lines that wobble and
// change pressure, hatching for shade, handwriting for titles. Coloured pencil and a yellow highlighter mark what matters.

import SwiftUI

// MARK: - Paper, graphite, handwriting

enum Ink {
    static let dark = Color(hex: 0x262628)
    static let soft = Color(hex: 0x59595E)
    static let hint = Color(hex: 0x717176)  // what a field could hold
    static let faint = Color(hex: 0xC4C4C9)
    static let red = Color(hex: 0xB02A20)
    static let paper = Color(hex: 0xFBFBFB)

    /// Graphite skips over the grain of the paper.
    static let lead = ImagePaint(image: Image(nsImage: grain(160, seed: 7) { v in (0x262626, 0.66 + 0.34 * v) }), scale: 0.5)
    static let paleLead = ImagePaint(image: Image(nsImage: grain(160, seed: 9) { v in (0x787878, 0.3 + 0.35 * v) }), scale: 0.5)
    static let tooth = Image(nsImage: grain(300, seed: 3) { v in (0x5A5A5A, v > 0.55 ? (v - 0.55) * 0.13 : 0) })
    static let highlighter = Color(hex: 0xFFDF3D, opacity: 0.62)

    /// A coloured pencil. Each colour's grain is made once.
    @MainActor static func crayon(_ hex: UInt32) -> ImagePaint {
        if let c = crayons[hex] { return c }
        let c = ImagePaint(image: Image(nsImage: grain(160, seed: UInt64(hex)) { v in (hex, 0.5 + 0.5 * v) }), scale: 0.5)
        crayons[hex] = c
        return c
    }
    @MainActor private static var crayons: [UInt32: ImagePaint] = [:]
    static let green: UInt32 = 0x2F8554

    /// A square of repeatable noise. `tone` turns 0...1 into (colour, opacity).
    private static func grain(_ px: Int, seed: UInt64, tone: (Double) -> (UInt32, Double)) -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: px * 4, bitsPerPixel: 32)!
        var dice = Dice(seed)
        let dots = rep.bitmapData!  // asked for once: asking again for every dot took nearly all the time
        for i in 0..<(px * px) {
            let (hex, alpha) = tone(dice.next())
            for c in 0..<3 { dots[i * 4 + c] = UInt8(Double((hex >> (16 - 8 * UInt32(c))) & 0xFF) * alpha) }
            dots[i * 4 + 3] = UInt8(255 * alpha)
        }
        let image = NSImage(size: NSSize(width: px, height: px))
        image.addRepresentation(rep)
        return image
    }
}

extension Font {
    /// Handwriting, for titles only: a whole page of it is tiring to read. Bradley Hand comes with every Mac.
    static func hand(_ size: CGFloat) -> Font { .custom("BradleyHandITCTT-Bold", size: size) }
    /// Everything else. Skia is drawn after ancient Greek inscriptions, so it's clear but not mechanical.
    static func text(_ size: CGFloat) -> Font { .custom("Skia-Regular", size: size) }
}

/// Repeatable random numbers: a line keeps its wobble when the window redraws.
struct Dice {
    private var s: UInt64
    init(_ seed: UInt64) { s = seed &* 2654435761 &+ 97; _ = next(); _ = next() }
    mutating func next() -> Double {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Double((s >> 33) & 0xFFFFFF) / Double(0x1000000)
    }
    mutating func around(_ v: Double) -> Double { (next() * 2 - 1) * v }
}

extension String {
    /// The same number for the same text, every time the app runs.
    var seed: UInt64 { utf8.reduce(5381) { ($0 &* 33) ^ UInt64($1) } % 100_000 }
}

// MARK: - Strokes

/// Finished drawings. The same line is asked for again on every redraw, and working out its wobble is the slow part.
enum Sketchbook {
    private struct Page: Hashable { let what: String, n: [Double], seed: UInt64 }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pages: [Page: Path] = [:]
    static func page(_ what: String, _ r: CGRect, _ n: [Double], _ seed: UInt64, draw: () -> Path) -> Path {
        let page = Page(what: what, n: [r.minX, r.minY, r.width, r.height] + n, seed: seed)
        lock.lock(); defer { lock.unlock() }
        if let done = pages[page] { return done }
        if pages.count > 1500 { pages.removeAll() }
        let new = draw()
        pages[page] = new
        return new
    }
}

enum Stroke {
    /// A line with changing pressure, as an outline to fill.
    static func ribbon(_ line: [CGPoint], width: Double, seed: UInt64, wobble: Double = 0.7, taper: Bool = true) -> Path {
        guard line.count > 1 else { return Path() }
        var dice = Dice(seed)
        let a = dice.next() * 6, b = dice.next() * 6, c = dice.next() * 6, d = dice.next() * 6
        var run = 0.0, left: [CGPoint] = [], right: [CGPoint] = []
        for i in line.indices {
            if i > 0 { run += hypot(line[i].x - line[i - 1].x, line[i].y - line[i - 1].y) }
            let p = line[max(i - 1, 0)], n = line[min(i + 1, line.count - 1)]
            let len = max(0.001, hypot(n.x - p.x, n.y - p.y)), nx = -(n.y - p.y) / len, ny = (n.x - p.x) / len
            let drift = (sin(run / 31 + a) * 0.65 + sin(run / 11 + b) * 0.35) * wobble
            let t = Double(i) / Double(line.count - 1)
            let ends = taper ? 0.45 + 0.55 * min(1, min(t, 1 - t) * 7) : 1
            let half = width / 2 * ends * (0.86 + 0.24 * sin(run / 23 + c) + 0.1 * sin(run / 7 + d))
            let q = CGPoint(x: line[i].x + nx * drift, y: line[i].y + ny * drift)
            left.append(CGPoint(x: q.x + nx * half, y: q.y + ny * half))
            right.append(CGPoint(x: q.x - nx * half, y: q.y - ny * half))
        }
        var path = Path()
        path.addLines(left + right.reversed())
        path.closeSubpath()
        return path
    }

    static func line(_ a: CGPoint, _ b: CGPoint, every step: Double = 6) -> [CGPoint] {
        let n = max(2, Int(hypot(b.x - a.x, b.y - a.y) / step))
        return (0...n).map { let t = Double($0) / Double(n); return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
    }

    /// Straight between points, or a smooth curve through them.
    static func through(_ p: [CGPoint], curved: Bool) -> [CGPoint] {
        guard p.count > 1 else { return p }
        var out: [CGPoint] = []
        for i in 0..<(p.count - 1) {
            let a = p[max(i - 1, 0)], b = p[i], c = p[i + 1], d = p[min(i + 2, p.count - 1)]
            for k in 0..<8 {
                let t = Double(k) / 8
                if curved {
                    func f(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                        let u = (c - a) * t, v = (2 * a - 5 * b + 4 * c - d) * t * t, w = (3 * b - a - 3 * c + d) * t * t * t
                        return 0.5 * (2 * b + u + v + w)
                    }
                    out.append(CGPoint(x: f(a.x, b.x, c.x, d.x), y: f(a.y, b.y, c.y, d.y)))
                } else {
                    out.append(CGPoint(x: b.x + (c.x - b.x) * t, y: b.y + (c.y - b.y) * t))
                }
            }
        }
        return out + [p[p.count - 1]]
    }

    /// Once around a rounded rectangle, starting somewhere along the top and running a little past the start.
    static func around(_ r: CGRect, radius: Double, seed: UInt64, over: Double = 12) -> [CGPoint] {
        var dice = Dice(seed)
        let q = min(radius, r.width / 2, r.height / 2)
        var p: [CGPoint] = []
        func arc(_ x: Double, _ y: Double, _ from: Double) {
            for k in 0...5 { let w = from + Double(k) / 5 * .pi / 2; p.append(CGPoint(x: x + cos(w) * q, y: y + sin(w) * q)) }
        }
        let x = r.minX + q + dice.next() * max(1, (r.width - 2 * q) * 0.35)
        p += line(CGPoint(x: x, y: r.minY), CGPoint(x: r.maxX - q, y: r.minY))
        arc(r.maxX - q, r.minY + q, -.pi / 2)
        p += line(CGPoint(x: r.maxX, y: r.minY + q), CGPoint(x: r.maxX, y: r.maxY - q))
        arc(r.maxX - q, r.maxY - q, 0)
        p += line(CGPoint(x: r.maxX - q, y: r.maxY), CGPoint(x: r.minX + q, y: r.maxY))
        arc(r.minX + q, r.maxY - q, .pi / 2)
        p += line(CGPoint(x: r.minX, y: r.maxY - q), CGPoint(x: r.minX, y: r.minY + q))
        arc(r.minX + q, r.minY + q, .pi)
        p += line(CGPoint(x: r.minX + q, y: r.minY), CGPoint(x: min(x + over, r.maxX - q), y: r.minY - 0.8))
        return p
    }
}

/// A ruled line, drawn without a ruler.
struct Rule: Shape {
    var width = 1.1
    var seed: UInt64 = 1
    func path(in r: CGRect) -> Path {
        Sketchbook.page("rule", r, [width], seed) {
            Stroke.ribbon(Stroke.line(CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)), width: width, seed: seed, wobble: 0.9)
        }
    }
}

/// A box, gone over twice.
struct Frame: Shape {
    var radius = 9.0
    var width = 1.5
    var seed: UInt64 = 1
    func path(in r: CGRect) -> Path { Sketchbook.page("frame", r, [radius, width], seed) { draw(r) } }
    private func draw(_ r: CGRect) -> Path {
        let b = r.insetBy(dx: 1.5, dy: 1.5)
        var p = Stroke.ribbon(Stroke.around(b, radius: radius, seed: seed), width: width, seed: seed)
        p.addPath(Stroke.ribbon(Stroke.around(b, radius: radius, seed: seed &+ 5), width: width * 0.5, seed: seed &+ 5, wobble: 1.3))
        return p
    }
}

/// Slanted strokes that fill a box, like shading with the side of the pencil.
struct Hatch: Shape {
    var gap = 5.0
    var width = 1.3
    var seed: UInt64 = 1
    func path(in r: CGRect) -> Path { Sketchbook.page("hatch", r, [gap, width], seed) { draw(r) } }
    private func draw(_ r: CGRect) -> Path {
        var dice = Dice(seed), p = Path(), x = r.minX - r.height * 0.6
        while x < r.maxX {
            let lean = r.height * 0.6 + dice.around(2)
            let a = CGPoint(x: x + dice.around(1), y: r.maxY + 1), b = CGPoint(x: x + lean, y: r.minY - 1)
            p.addPath(Stroke.ribbon(Stroke.line(a, b), width: width, seed: seed &+ UInt64(abs(x) * 3), wobble: 0.6, taper: false))
            x += gap * (0.75 + dice.next() * 0.5)
        }
        return p
    }
}

/// A patch of coloured pencil, not quite inside the lines.
struct Shade: View {
    let colour: UInt32
    var seed: UInt64 = 1
    var body: some View {
        Hatch(gap: 2.6, width: 2.1, seed: seed).fill(Ink.crayon(colour)).clipShape(RoundedRectangle(cornerRadius: 6)).opacity(0.62)
            .accessibilityHidden(true)
    }
}

/// One swipe of a highlighter, a bit uneven at the ends.
struct Swipe: Shape {
    var seed: UInt64 = 1
    func path(in r: CGRect) -> Path {
        var dice = Dice(seed), p = Path()
        let a = r.minX - 5 + dice.around(2), b = r.maxX + 5 + dice.around(2), lean = 3.0
        p.move(to: CGPoint(x: a + lean, y: r.minY + dice.around(1)))
        p.addQuadCurve(to: CGPoint(x: b + lean, y: r.minY + dice.around(1.5)), control: CGPoint(x: r.midX, y: r.minY + dice.around(2)))
        p.addLine(to: CGPoint(x: b - lean, y: r.maxY + dice.around(1)))
        p.addQuadCurve(to: CGPoint(x: a - lean, y: r.maxY + dice.around(1.5)), control: CGPoint(x: r.midX, y: r.maxY + dice.around(2)))
        p.closeSubpath()
        return p
    }
}

extension View {
    func highlighted(_ on: Bool = true, seed: UInt64 = 1) -> some View {
        background { Highlight(on: on, seed: seed) }
    }
}

private struct Highlight: View {
    let on: Bool
    let seed: UInt64
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack {
            if on { Swipe(seed: seed).fill(Ink.highlighter).padding(.vertical, 1).transition(still ? .opacity : .drawn) }
        }
        .animation(.easeOut(duration: 0.26), value: on)
    }
}

// MARK: - Drawn as you watch

/// Shows something from the left, the way a hand would draw it.
struct Wipe: ViewModifier, Animatable {
    var part: Double
    nonisolated var animatableData: Double { get { part } set { part = newValue } }
    func body(content: Content) -> some View {
        content.mask { GeometryReader { g in Rectangle().frame(width: max(0, (g.size.width + 28) * part), height: g.size.height + 28).offset(x: -14, y: -14) } }
    }
}

extension AnyTransition {
    /// Drawn from left to right, rubbed out all at once.
    static var drawn: AnyTransition { .asymmetric(insertion: .modifier(active: Wipe(part: 0), identity: Wipe(part: 1)), removal: .opacity) }
}

/// The line under a heading, drawn when the page opens.
struct Underline: View {
    var seed: UInt64 = 12
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var there = false
    var body: some View {
        Rule(width: 1.8, seed: seed).fill(Ink.lead).frame(height: 5).modifier(Wipe(part: there || still ? 1 : 0))
            .onAppear { withAnimation(.timingCurve(0.3, 0.1, 0.2, 1, duration: 0.5)) { there = true } }
    }
}

/// Something under the cursor is gone over with the pencil a few times, and never quite the same way. `content` gets the
/// number of the drawing.
struct Boil<Content: View>: View {
    let on: Bool
    @ViewBuilder let content: (UInt64) -> Content
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawing: UInt64 = 0
    var body: some View {
        content(drawing * 17).task(id: on) {
            guard on, !still else { return }
            for _ in 0..<5 {
                drawing = (drawing + 1) % 3
                do { try await Task.sleep(for: .milliseconds(110)) } catch { return }
            }
        }
    }
}

// MARK: - Drawn symbols

/// Every symbol in the app, as a few strokes in a 24 x 24 box.
enum Mark: String {
    case envelope, cloud, at, chat, camera, briefcase, note, arrowUp, cross, person
    case lock, key, plus, minus, dots, ok, warning, clipboard, clock, drive, calendar, touch, down, back, forward, paper, bullet, tick, circle
    case globe, book, star, heart, bolt, play, bell, home, bag, tag, bookmark, compass, flame, cup

    fileprivate typealias S = (curved: Bool, p: [Double])
    fileprivate static func ring(_ x: Double, _ y: Double, _ r: Double, _ ry: Double? = nil) -> S {
        (true, (0...9).flatMap { k -> [Double] in let w = -1.9 + Double(k) / 8 * 2 * .pi; return [x + cos(w) * r, y + sin(w) * (ry ?? r)] })
    }

    fileprivate var strokes: [S] {
        switch self {
        case .envelope: return [(false, [3, 6, 21, 5.6, 21.2, 18.6, 2.8, 18.8, 3, 5.6]), (false, [3.2, 6.4, 12, 13.6, 20.8, 6])]
        case .cloud: return [(true, [6.5, 18.5, 3, 17, 3, 13, 6.4, 11.6, 7.5, 7.4, 12, 5.6, 16, 7.6, 17, 11, 20.6, 12.4, 21, 16.6, 17.8, 18.6, 12, 18.7, 6, 18.5])]
        case .at: return [Mark.ring(12, 12, 3.6), (true, [15.6, 8.4, 15.4, 14.4, 17.6, 15.6, 20.4, 13, 20, 8, 16, 4, 11, 3.4, 5.6, 6.4, 3.4, 12, 5.6, 18, 11, 20.8, 16, 19.8])]
        case .chat: return [(true, [8.4, 17, 4, 15, 3, 10.4, 5.6, 6, 12, 4.4, 18.4, 6, 21, 10.4, 19, 15.2, 12.4, 17.2]), (false, [12.4, 17.2, 7, 21, 8.4, 16.8]),
                            Mark.ring(9, 10.8, 0.7), Mark.ring(15, 10.8, 0.7)]
        case .camera: return [(true, [6.6, 3.6, 12, 3.3, 17.4, 3.6, 20.4, 6.4, 20.8, 12, 20.4, 17.6, 17.4, 20.5, 12, 20.8, 6.6, 20.5, 3.6, 17.6, 3.2, 12, 3.6, 6.4, 7, 3.6]),
                              Mark.ring(12, 12.2, 4.3), Mark.ring(17, 7.1, 0.7)]
        case .briefcase: return [(false, [3, 8, 21, 7.8, 21.2, 19.8, 2.8, 20, 3, 7.6]), (false, [8.6, 7.8, 8.8, 4.6, 15.2, 4.4, 15.4, 7.8]), (true, [3, 12.6, 8, 14, 16, 14, 21, 12.4]), (false, [12, 12.8, 12, 15.4])]
        case .note: return [Mark.ring(7.6, 17.6, 3, 2.6), Mark.ring(7.6, 17.6, 1.4, 1.2), (false, [10.7, 17.6, 10.9, 3.4]), (true, [10.9, 3.4, 12.6, 7, 16, 8.8, 19, 9])]
        case .arrowUp: return [(false, [12, 3, 20.4, 11.4, 15.6, 11.5, 15.7, 20.4, 8.4, 20.5, 8.5, 11.5, 3.6, 11.5, 12.4, 2.8])]
        case .cross: return [(false, [4.6, 4.4, 19.4, 19.8]), (false, [19.6, 4.2, 4.4, 19.8])]
        case .person: return [Mark.ring(12, 8, 4), (true, [4, 20.6, 5.6, 15.6, 12, 14, 18.4, 15.6, 20, 20.6])]
        case .lock: return [(false, [5, 11, 19, 10.8, 19.2, 20.8, 4.8, 21, 5, 10.6]), (true, [8, 11, 7.8, 6.6, 12, 3.4, 16.2, 6.6, 16, 11]), Mark.ring(12, 15, 1), (false, [12, 15.8, 12, 18.2])]
        case .key: return [Mark.ring(7.4, 8, 4.4), Mark.ring(6.4, 7, 1), (false, [10.6, 11.2, 20.6, 20.8]), (false, [16, 16.4, 18.6, 13.8]), (false, [18.8, 19, 21.4, 16.6])]
        case .plus: return [(false, [12, 4, 12.2, 20]), (false, [4, 12.2, 20, 12])]
        case .minus: return [(false, [4.6, 12.2, 19.4, 12])]
        case .dots: return [5, 12, 19].flatMap { [Mark.ring($0, 12, 1.3), Mark.ring($0, 12, 0.5)] }
        case .ok: return [Mark.ring(12, 12, 9.2), (false, [7.4, 12.4, 10.8, 16, 17.4, 7.6])]
        case .warning: return [(false, [12, 3, 21.6, 20, 2.4, 20.2, 12.4, 2.8]), (false, [12, 9, 12, 14.4]), Mark.ring(12, 17.2, 0.6)]
        case .clipboard: return [(false, [8, 5, 4.8, 5, 4.8, 21.2, 19.2, 21, 19.2, 5, 16, 5]), (false, [8.4, 3.4, 15.6, 3.2, 15.8, 6.8, 8.2, 7, 8.4, 3.2]), (false, [8, 11.6, 16, 11.4]), (false, [8, 15.6, 13.6, 15.4])]
        case .clock: return [Mark.ring(12, 12, 8.6), (true, [12, 6.8, 12.1, 12, 15.6, 14.2])]
        case .drive: return [(false, [5.6, 5, 18.4, 5, 21.2, 14, 21.2, 19.4, 2.8, 19.6, 2.8, 14, 5.8, 4.8]), (false, [2.8, 14, 21.2, 13.8]), Mark.ring(17.4, 16.8, 0.6)]
        case .calendar: return [(false, [3.4, 5.4, 20.6, 5.2, 20.8, 20.6, 3.2, 20.8, 3.4, 5]), (false, [3.4, 9.8, 20.6, 9.6]), (false, [8, 3, 8, 7]), (false, [16, 3, 16, 7]), (false, [8.4, 14.8, 11, 17.4, 15.8, 12.4])]
        case .touch: return [(true, [5, 15, 4.6, 9, 8, 4.4, 13, 3.4, 18, 6, 19.8, 11]), (true, [7.6, 18.4, 8, 11, 11, 7.6, 15, 8.6, 16.4, 13, 15.6, 19]), (true, [11, 21, 12, 16, 12, 11.8]), (true, [19.6, 14, 19, 18])]
        case .down: return [(false, [6, 9.4, 12, 15.4, 18, 9.2])]
        case .back: return [(false, [15, 5, 8.6, 12, 15.2, 19])]
        case .forward: return [(false, [9, 5, 15.4, 12, 8.8, 19])]
        case .paper: return [(false, [5.4, 3, 14.6, 3, 19, 7.6, 19, 21, 5.2, 21, 5.4, 2.8]), (false, [14.4, 3.2, 14.6, 8, 19, 7.8]), (false, [8.4, 12.4, 15.6, 12.2]), (false, [8.4, 16.4, 13.4, 16.2])]
        case .bullet: return [Mark.ring(12, 12, 2.2), Mark.ring(12, 12, 1)]
        case .tick: return [(false, [3.6, 12.6, 9.6, 19.4, 21.4, 3.6])]
        case .circle: return [Mark.ring(12, 12, 9.2)]
        case .globe: return [Mark.ring(12, 12, 9), Mark.ring(12, 12, 4.1, 9), (false, [3.2, 12, 20.8, 12]), (false, [5.4, 7.2, 18.6, 7.2]), (false, [5.4, 16.8, 18.6, 16.8])]
        case .book: return [(false, [4, 5, 11.8, 6.2, 12, 19.6, 4, 18.4, 4, 5]), (false, [20, 5, 12.2, 6.2, 12, 19.6, 20, 18.4, 20, 5])]
        case .star: return [(false, [12, 3, 14.8, 9, 21.2, 9.6, 16.4, 14, 17.8, 20.4, 12, 17.2, 6.2, 20.4, 7.6, 14, 2.8, 9.6, 9.2, 9, 12, 3])]
        case .heart: return [(true, [12, 20, 5, 14.4, 3.2, 9.4, 5.6, 5.2, 9.8, 5, 12, 8.2, 14.2, 5, 18.4, 5.2, 20.8, 9.4, 19, 14.4, 12, 20])]
        case .bolt: return [(false, [13.8, 2.8, 5.2, 13.4, 11.8, 13.2, 10.2, 21.2, 18.8, 10.6, 12.2, 10.8, 13.8, 2.8])]
        case .play: return [Mark.ring(12, 12, 9.2), (false, [10, 7.8, 16.4, 12, 10, 16.2, 10, 7.8])]
        case .bell: return [(true, [5.4, 16.4, 6.4, 11, 7.6, 6.6, 12, 4.6, 16.4, 6.6, 17.6, 11, 18.6, 16.4]), (false, [4, 16.6, 20, 16.4]), (true, [9.6, 16.8, 10.4, 19.6, 12, 20, 13.6, 19.6, 14.4, 16.8])]
        case .home: return [(false, [3.2, 11.4, 12, 4, 20.8, 11.4]), (false, [5.8, 10.2, 5.8, 20.4, 18.2, 20.4, 18.2, 10.2]), (false, [10, 20.4, 10, 14.4, 14, 14.4, 14, 20.4])]
        case .bag: return [(false, [4.6, 8, 19.4, 8, 20.4, 20.4, 3.6, 20.4, 4.6, 8]), (true, [8.4, 8, 8.6, 4.2, 12, 3.2, 15.4, 4.2, 15.6, 8])]
        case .tag: return [(false, [4, 4, 11.4, 4, 20.4, 13, 13, 20.4, 4, 11.4, 4, 4]), Mark.ring(8.4, 8.4, 1.3)]
        case .bookmark: return [(false, [6.2, 3.6, 17.8, 3.6, 17.8, 20.4, 12, 15.8, 6.2, 20.4, 6.2, 3.6])]
        case .compass: return [Mark.ring(12, 12, 9.2), (false, [15.8, 8.2, 13.2, 13.2, 8.2, 15.8, 10.8, 10.8, 15.8, 8.2])]
        case .flame: return [(true, [12, 3.2, 16.6, 8.6, 18.2, 13.4, 16.4, 18.4, 12, 20.6, 7.6, 18.4, 5.8, 13.4, 8.4, 8.6, 12, 3.2]), (true, [12, 11.4, 14, 14.6, 12, 18.2, 10, 14.6, 12, 11.4])]
        case .cup: return [(false, [4.6, 7.4, 16.4, 7.4, 15.6, 16.8, 12.6, 19.2, 8.4, 19.2, 5.4, 16.8, 4.6, 7.4]), (true, [16.2, 9.4, 19.6, 10, 19.4, 13.4, 15.8, 14.4]), (false, [4.4, 20.6, 16.8, 20.6])]
        }
    }
}

struct MarkShape: Shape {
    let mark: Mark
    var weight = 1.0
    var seed: UInt64 = 1
    func path(in r: CGRect) -> Path { Sketchbook.page(mark.rawValue, r, [weight], seed) { draw(r) } }
    private func draw(_ r: CGRect) -> Path {
        let k = min(r.width, r.height) / 24, w = max(1.35, min(24 * k * 0.062, 3)) * weight
        var out = Path()
        for (i, s) in mark.strokes.enumerated() {
            let p = stride(from: 0, to: s.p.count - 1, by: 2).map { CGPoint(x: r.minX + s.p[$0] * k, y: r.minY + s.p[$0 + 1] * k) }
            let line = Stroke.through(p, curved: s.curved), n = seed &+ UInt64(i) &* 11
            out.addPath(Stroke.ribbon(line, width: w, seed: mark == .dots ? seed : n, wobble: mark == .dots ? 0 : 0.35 * k))  // three dots alike
            if k > 1.2 { out.addPath(Stroke.ribbon(line, width: w * 0.5, seed: n &+ 3, wobble: 1.1 * k)) }
        }
        return out
    }
}

struct MarkView: View {
    let mark: Mark
    var size: CGFloat = 18
    var weight = 1.0
    var colour: UInt32? = nil  // shaded in with this pencil
    var seed: UInt64 = 1
    var body: some View {
        MarkShape(mark: mark, weight: weight, seed: seed)
            .fill(mark == .warning ? AnyShapeStyle(Ink.red) : mark == .ok ? AnyShapeStyle(Ink.crayon(Ink.green)) : AnyShapeStyle(Ink.lead))
            .background { if let colour { Shade(colour: colour, seed: UInt64(colour)).padding(-size * 0.03).offset(x: size * 0.07, y: size * 0.07) } }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

extension Label where Title == Text, Icon == MarkView {
    init(_ title: String, mark: Mark) { self.init { Text(title) } icon: { MarkView(mark: mark) } }
}

struct PencilLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 9) {
            configuration.icon.padding(.top, -1)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Controls

struct PencilButton: ButtonStyle {
    enum Kind { case plain, shaded, bare, link }
    var kind = Kind.plain
    var seed: UInt64 = 1

    func makeBody(configuration: Configuration) -> some View { Drawn(c: configuration, kind: kind, seed: seed) }

    private struct Drawn: View {
        let c: ButtonStyleConfiguration
        let kind: Kind
        let seed: UInt64
        @State private var over = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size

        var body: some View {
            let small = size == .small || size == .mini, large = size == .large
            let hot = enabled && (over || c.isPressed)
            let kind = self.kind == .shaded && !enabled ? .plain : self.kind
            c.label
                .font(.text(small ? 13 : large ? 15.5 : 14))
                .lineLimit(1)
                .foregroundStyle(kind == .shaded ? Color.white : Ink.dark)
                .padding(.horizontal, kind == .link || kind == .bare ? 3 : small ? 11 : large ? 18 : 13)
                .padding(.vertical, kind == .bare ? 3 : small ? 5 : large ? 9 : 6)
                .background {
                    switch kind {
                    case .plain:
                        ZStack {
                            Hatch(gap: c.isPressed ? 3.4 : 5.5, width: 1.2, seed: seed).fill(Ink.paleLead).clipShape(RoundedRectangle(cornerRadius: 9).inset(by: 2))
                                .modifier(Wipe(part: hot ? 1 : 0))
                            Boil(on: hot) { Frame(seed: seed &+ $0).fill(Ink.lead) }
                        }
                    case .shaded:
                        ZStack {
                            RoundedRectangle(cornerRadius: 9).inset(by: 1.5).fill(Color(hex: hot ? 0x1C1C1E : 0x3A3A3D))
                            Hatch(gap: 3.6, width: 1.9, seed: seed).fill(Color(hex: 0x1C1C1E, opacity: 0.55)).clipShape(RoundedRectangle(cornerRadius: 9).inset(by: 1.5))
                            Boil(on: hot) { Frame(width: 2, seed: seed &+ $0).fill(Ink.lead) }
                        }
                    case .link:
                        Rule(width: hot ? 1.8 : 1.1, seed: seed).fill(Ink.lead).frame(height: 4).frame(maxHeight: .infinity, alignment: .bottom)
                    case .bare:
                        Boil(on: hot) { MarkShape(mark: .circle, seed: seed &+ $0).fill(Ink.paleLead) }
                            .aspectRatio(1, contentMode: .fit)  // in the middle, however wide the button is
                            .opacity(hot ? 1 : 0)
                    }
                }
                .opacity(enabled ? 1 : 0.5)
                .offset(y: c.isPressed ? 0.8 : 0)
                .contentShape(Rectangle())
                .onHover { over = $0 }
                .animation(.easeOut(duration: 0.18), value: over)
        }
    }
}

extension ButtonStyle where Self == PencilButton {
    static var pencil: PencilButton { PencilButton() }
    static var shaded: PencilButton { PencilButton(kind: .shaded, seed: 4) }
    static var bare: PencilButton { PencilButton(kind: .bare, seed: 6) }
    static var underlined: PencilButton { PencilButton(kind: .link, seed: 8) }
}

/// The first line of a label in full, the ones under it smaller and lighter.
struct TwoLines<L: View>: View {
    let label: L
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Group(subviews: label) { parts in
                ForEach(Array(parts.enumerated()), id: \.element.id) { i, part in
                    part.font(.text(i == 0 ? 15 : 13)).foregroundStyle(i == 0 ? Ink.dark : Ink.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// A box to tick.
struct TickBox: View {
    let on: Bool
    var seed: UInt64 = 2
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack {
            Frame(radius: 3, width: 1.5, seed: seed).fill(Ink.lead).frame(width: 18, height: 18)
            if on {
                MarkShape(mark: .tick, weight: 1.9, seed: seed).fill(Ink.crayon(Ink.green)).frame(width: 21, height: 21).offset(x: 3, y: -4)
                    .transition(still ? .opacity : .drawn)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

struct PencilToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { withAnimation(.easeOut(duration: 0.22)) { configuration.isOn.toggle() } } label: {
            HStack(alignment: .top, spacing: 10) {
                TickBox(on: configuration.isOn)
                TwoLines(label: configuration.label)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

struct PencilRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            TwoLines(label: configuration.label)
            Spacer(minLength: 12)
            configuration.content.font(.text(14.5)).foregroundStyle(Ink.soft).multilineTextAlignment(.trailing)
        }
    }
}

/// A labelled line to write on.
struct PencilField: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var secure = false
    var mono = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).font(.text(15)).accessibilityHidden(true)
            Group {
                if secure {
                    SecureField(title, text: $text, prompt: Text(" "))
                } else {
                    TextField(title, text: $text, prompt: Text(" "), axis: mono ? .vertical : .horizontal)
                }
            }
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(mono ? .system(size: 15, design: .monospaced) : .text(15))
            .autocorrectionDisabled()
            .focused($focused)
            .accessibilityHint(prompt)
            .overlay(alignment: .topLeading) {  // drawn here: macOS draws its own as dark as real text until you click in the field
                if text.isEmpty { Text(prompt).font(mono ? .system(size: 15, design: .monospaced) : .text(15)).foregroundStyle(Ink.hint).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .padding(.bottom, 5)
            .background(alignment: .bottom) {
                Rule(width: focused ? 2 : 1.1, seed: title.seed).fill(Ink.lead).frame(height: 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}

/// A row with a menu of choices.
struct PencilPicker<T: Hashable>: View {
    let title: String
    @Binding var selection: T
    let options: [(T, String)]

    var body: some View {
        LabeledContent(title) {
            Menu {
                Picker(title, selection: $selection) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
                    .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 7) {
                    Text(options.first { $0.0 == selection }?.1 ?? "Choose")
                    MarkView(mark: .down, size: 11)
                }
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(PencilButton(seed: title.seed))
            .fixedSize()
            .accessibilityLabel(title)
            .accessibilityValue(options.first { $0.0 == selection }?.1 ?? "")
        }
    }
}

/// A number with − and +. Hold to go faster.
struct PencilStepper: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let words: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button { value = max(range.lowerBound, value - 1) } label: { MarkView(mark: .minus, size: 13) }
                    .disabled(value <= range.lowerBound).accessibilityLabel("Fewer")
                Text(words(value)).foregroundStyle(Ink.dark).frame(minWidth: 74).multilineTextAlignment(.center)
                Button { value = min(range.upperBound, value + 1) } label: { MarkView(mark: .plus, size: 13) }
                    .disabled(value >= range.upperBound).accessibilityLabel("More")
            }
            .buttonStyle(.bare)
            .buttonRepeatBehavior(.enabled)
        }
    }
}

/// A length of time in days, hours and minutes, each to type in yourself. − and + (or the arrow keys) change the part you're in.
struct PencilLength: View {
    let title: String
    @Binding var minutes: Int
    let most: Int
    var first = false  // the first thing to fill in on its sheet: start on the hours

    private enum Part: Int, CaseIterable {
        case days = 1440, hours = 60, minutes = 1
        func word(_ n: Int) -> String { self == .days ? (n == 1 ? "day" : "days") : self == .hours ? (n == 1 ? "hour" : "hours") : "min" }
    }
    @FocusState private var part: Part?
    @State private var last = Part.minutes
    @State private var numbers: [Part: Int] = [:]  // as typed: "90" minutes stays 90 until you leave the field
    @State private var typing: (part: Part, text: String)?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 12) {
                ForEach(Part.allCases, id: \.self) { field($0) }
                HStack(spacing: 6) {
                    Button { step(-1) } label: { MarkView(mark: .minus, size: 13) }.disabled(minutes <= 0).accessibilityLabel("Shorter")
                    Button { step(1) } label: { MarkView(mark: .plus, size: 13) }.disabled(minutes >= most).accessibilityLabel("Longer")
                }
                .buttonStyle(.bare)
                .buttonRepeatBehavior(.enabled)
            }
        }
        .onAppear { split() }
        .task { if first { part = .hours } }
        .onChange(of: minutes) { _, m in if m != sum { split() } }
        .onChange(of: part) { _, now in
            split()
            guard let now else { return }
            last = now
            Task {  // what you type replaces the number, wherever you clicked in it
                repeat { try? await Task.sleep(for: .milliseconds(30)) } while NSEvent.pressedMouseButtons != 0
                try? await Task.sleep(for: .milliseconds(40))  // the click itself puts the cursor somewhere first
                if part == now { NSApp.windows.lazy.compactMap { $0.firstResponder as? NSTextView }.first(where: \.isFieldEditor)?.selectAll(nil) }
            }
        }
    }

    private func field(_ p: Part) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            TextField(p.word(2), text: Binding(get: { typing?.part == p ? typing!.text : String(numbers[p] ?? 0) }, set: { type($0, p) }))
                .labelsHidden().textFieldStyle(.plain).font(.text(15)).multilineTextAlignment(.center)
                .focused($part, equals: p)
                .onKeyPress(.upArrow) { step(1); return .handled }
                .onKeyPress(.downArrow) { step(-1); return .handled }
                .frame(width: 32).padding(.vertical, 4)
                .background(alignment: .bottom) { Rule(width: part == p ? 2 : 1.1, seed: UInt64(p.rawValue)).fill(Ink.lead).frame(height: 4) }
                .accessibilityLabel("\(title), \(p.word(2))")
            Text(p.word(numbers[p] ?? 0)).foregroundStyle(Ink.soft).onTapGesture { part = p }.accessibilityHidden(true)
        }
    }

    private var sum: Int { numbers.reduce(0) { $0 + $1.key.rawValue * $1.value } }

    private func split() {
        numbers = [.days: minutes / 1440, .hours: minutes % 1440 / 60, .minutes: minutes % 60]
        typing = nil
    }

    private func type(_ text: String, _ p: Part) {
        let digits = String(text.filter(\.isASCII).filter(\.isNumber).prefix(4))
        guard part == p, digits != String(numbers[p] ?? 0) || typing != nil else { return }
        typing = (p, digits)
        numbers[p] = Int(digits) ?? 0
        minutes = sum
    }

    /// One day, one hour, or to the next five minutes.
    private func step(_ way: Int) {
        let p = part ?? last
        let next = p != .minutes ? minutes + way * p.rawValue : way > 0 ? (minutes / 5 + 1) * 5 : (minutes + 4) / 5 * 5 - 5
        minutes = min(most, max(0, next))
        split()
    }
}

/// A date and time: written out, with a little calendar to circle the day in.
struct PencilDate: View {
    let title: String
    @Binding var date: Date
    let lowest: Date
    var startOpen = false  // for looking at it in the demo
    @State private var open = false
    @State private var month = Date()

    private var cal: Calendar { Calendar.current }

    var body: some View {
        VStack(spacing: 10) {
            LabeledContent(title) {
                Button { month = date; withAnimation(.easeOut(duration: 0.18)) { open.toggle() } } label: {
                    HStack(spacing: 7) {
                        MarkView(mark: .calendar, size: 16)
                        Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute()))
                    }
                }
                .buttonStyle(PencilButton(seed: 21))
                .accessibilityHint(open ? "Closes the calendar" : "Opens the calendar")
            }
            if open { calendar.transition(.opacity) }
        }
        .onAppear { if startOpen { month = date; open = true } }
    }

    private var days: [Date?] {
        let first = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let n = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        return Array(repeating: nil, count: lead) + (0..<n).map { cal.date(byAdding: .day, value: $0, to: first) }
    }

    private func move(_ by: Int) { month = cal.date(byAdding: .month, value: by, to: month) ?? month }

    private func set(day: Date? = nil, hour: Int? = nil, minute: Int? = nil) {
        let d = day ?? date
        date = cal.date(bySettingHour: hour ?? cal.component(.hour, from: date), minute: minute ?? cal.component(.minute, from: date), second: 0, of: d) ?? date
    }

    private var calendar: some View {
        let names = (0..<7).map { cal.veryShortStandaloneWeekdaySymbols[($0 + cal.firstWeekday - 1) % 7] }
        let hour = cal.component(.hour, from: date), minute = cal.component(.minute, from: date)
        return VStack(spacing: 6) {
            HStack {
                Button { move(-1) } label: { MarkView(mark: .back, size: 14) }
                    .disabled(cal.compare(month, to: lowest, toGranularity: .month) != .orderedDescending).accessibilityLabel("Previous month")
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year())).font(.hand(19))
                Spacer()
                Button { move(1) } label: { MarkView(mark: .forward, size: 14) }.accessibilityLabel("Next month")
            }
            .buttonStyle(.bare)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 1) {
                ForEach(0..<7, id: \.self) { Text(names[$0]).font(.text(12)).foregroundStyle(Ink.soft).accessibilityHidden(true) }
                ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                    if let d { day(d) } else { Color.clear.frame(height: 28) }
                }
            }
            HStack(spacing: 6) {
                Text("At").foregroundStyle(Ink.soft)
                small("Hour", [Int](0...23), hour) { h in (cal.date(bySettingHour: h, minute: 0, second: 0, of: date) ?? date).formatted(.dateTime.hour()) } pick: { set(hour: $0) }
                Text(":")
                small("Minute", Array(Set(stride(from: 0, to: 60, by: 5)).union([minute])).sorted(), minute) { String(format: "%02d", $0) } pick: { set(minute: $0) }
            }
            .font(.text(14.5)).padding(.top, 4)
        }
        .padding(14)
        .background(Frame(radius: 12, seed: 33).fill(Ink.paleLead))
    }

    private func day(_ d: Date) -> some View {
        let chosen = cal.isDate(d, inSameDayAs: date), past = cal.compare(d, to: lowest, toGranularity: .day) == .orderedAscending
        let n = cal.component(.day, from: d)
        return Button { set(day: d) } label: {
            Text("\(n)").font(.text(14.5)).foregroundStyle(past ? Ink.faint : Ink.dark)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background {
                    if chosen {
                        Circle().fill(Ink.highlighter).frame(width: 27, height: 27).offset(x: 1, y: 1)
                        MarkShape(mark: .circle, weight: 1.5, seed: UInt64(n)).fill(Ink.lead).frame(width: 31, height: 31)
                    }
                }
                .overlay(alignment: .bottom) { if cal.isDateInToday(d) { Rule(seed: 3).fill(Ink.lead).frame(width: 16, height: 3) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(past)
        .accessibilityLabel(d.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func small(_ name: String, _ values: [Int], _ now: Int, words: @escaping (Int) -> String, pick: @escaping (Int) -> Void) -> some View {
        Menu {
            Picker(name, selection: Binding(get: { now }, set: pick)) { ForEach(values, id: \.self) { Text(words($0)).tag($0) } }
                .pickerStyle(.inline).labelsHidden()
        } label: { Text(words(now)) }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(PencilButton(seed: name.seed)).controlSize(.small).fixedSize()
        .accessibilityLabel(name)
    }
}

/// How far along, shaded in.
struct PencilBar: View {
    let fraction: Double
    var busy = false  // a pencil is at it
    var body: some View {
        GeometryReader { g in
            Hatch(gap: 3, width: 1.9, seed: 5).fill(Ink.crayon(0x3F78BD))
                .clipShape(RoundedRectangle(cornerRadius: 4).inset(by: 2))
                .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * min(1, max(0.02, fraction))) }
                .overlay(Frame(radius: 4, width: 1.2, seed: 5).fill(Ink.lead))
                .overlay(alignment: .topLeading) { if busy { Scribbling().offset(x: g.size.width * min(1, max(0.02, fraction)) - 3, y: -15) } }
        }
        .frame(width: 64, height: 13)
        .accessibilityElement()
        .accessibilityLabel("\(Int(fraction * 100)) percent")
    }
}

/// A round timer: a pencil ring that fills up with highlighter, with room for the time in the middle.
struct PencilDial: View {
    let fraction: Double
    private let band = 11.0

    var body: some View {
        ZStack {
            Ring(inset: 2 + band / 2, part: min(1, max(0.012, fraction)), width: band - 1).fill(Ink.highlighter)
            Ring(inset: 2, width: 1.7, seed: 3).fill(Ink.lead)
            Ring(inset: 2 + band, width: 1.2, seed: 8).fill(Ink.lead)
            Ticks(inset: 2, long: band).fill(Ink.lead)
        }
        .accessibilityHidden(true)
    }

    /// Around once (or part of the way), clockwise from the top.
    private struct Ring: Shape {
        let inset: Double
        var part = 1.0
        let width: Double
        var seed: UInt64 = 1
        func path(in r: CGRect) -> Path { Sketchbook.page("ring", r, [inset, width, (part * 2000).rounded()], seed) { draw(r) } }
        private func draw(_ r: CGRect) -> Path {
            let q = min(r.width, r.height) / 2 - inset, whole = part >= 1 && width < 5, turn = (whole ? 1.03 : part) * 2 * .pi  // a drawn circle overlaps itself a bit
            let n = max(3, Int(turn * q / 5))
            return Stroke.ribbon((0...n).map { let a = Double($0) / Double(n) * turn - .pi / 2; return CGPoint(x: r.midX + cos(a) * q, y: r.midY + sin(a) * q) },
                                 width: width, seed: seed, wobble: width < 5 ? 0.9 : 0.4, taper: whole)
        }
    }

    /// The twelve marks of a clock.
    private struct Ticks: Shape {
        let inset: Double, long: Double
        func path(in r: CGRect) -> Path {
            Sketchbook.page("ticks", r, [inset, long], 1) {
                var p = Path()
                let q = min(r.width, r.height) / 2 - inset
                for k in 0..<12 {
                    let a = Double(k) / 12 * 2 * .pi, l = k % 3 == 0 ? long : long * 0.45
                    p.addPath(Stroke.ribbon(Stroke.line(CGPoint(x: r.midX + sin(a) * q, y: r.midY - cos(a) * q), CGPoint(x: r.midX + sin(a) * (q - l), y: r.midY - cos(a) * (q - l)), every: 3),
                                            width: k % 3 == 0 ? 1.5 : 1.1, seed: UInt64(k + 20), wobble: 0.4))
                }
                return p
            }
        }
    }
}

/// While something loads: a circle being drawn.
struct PencilWait: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawn = false
    var body: some View {
        Circle().trim(from: 0, to: drawn || still ? 1 : 0.05).stroke(Ink.lead, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-100)).frame(width: 34, height: 34)
            .onAppear { if !still { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { drawn = true } } }
            .accessibilityLabel("One moment")
    }
}

// MARK: - More

/// ⋯ after a row: a slip of paper with everything else you can do with it. `items` are the ones a right-click on the row shows.
struct MoreButton<Items: View>: View {
    let name: String
    @ViewBuilder let items: () -> Items
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { MarkView(mark: .dots, size: 18).frame(width: 32, height: 20) }
            .buttonStyle(.bare)
            .padding(.horizontal, -7)  // easier to hit than it looks
            .help("More for \(name)")
            .accessibilityLabel("More for \(name)")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 1) { items() }
                    .buttonStyle(MoreChoice { open = false })
                    .toggleStyle(MoreTick())
                    .environment(\.onSlip, true)
                    .padding(7)
                    .frame(minWidth: 170).fixedSize()
                    .background(Ink.paper)
                    .environment(\.colorScheme, .light)
            }
    }
}

/// Choices behind one line: folded out on the slip, a submenu in a right-click menu.
struct MoreGroup<Items: View>: View {
    let title: String
    @ViewBuilder let items: () -> Items
    @Environment(\.onSlip) private var onSlip
    @State private var open = false

    init(_ title: String, @ViewBuilder items: @escaping () -> Items) { self.title = title; self.items = items }

    var body: some View {
        if onSlip {
            VStack(alignment: .leading, spacing: 1) {
                Button { open.toggle() } label: {
                    MoreLine { Text(title); Spacer(minLength: 14); MarkView(mark: .down, size: 11).rotationEffect(.degrees(open ? 180 : 0)) }
                }
                .buttonStyle(.plain)
                if open { items().padding(.leading, 14) }
            }
        } else {
            Menu(title) { items() }
        }
    }
}

/// A choice in red. (On the slip, a button with the destructive role doesn't answer to clicks, so there it's only the colour.)
struct MoreDelete: View {
    let title: String
    let action: () -> Void
    @Environment(\.onSlip) private var onSlip

    init(_ title: String, action: @escaping () -> Void) { self.title = title; self.action = action }

    var body: some View {
        if onSlip { Button(action: action) { Text(title).foregroundStyle(Ink.red) } } else { Button(title, role: .destructive, action: action) }
    }
}

/// A few words on the slip, nothing to click.
struct MoreNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.text(14)).foregroundStyle(Ink.soft).multilineTextAlignment(.leading).padding(.horizontal, 9).padding(.vertical, 5)
    }
}

/// One line on the slip, marked while you point at it.
private struct MoreLine<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var over = false
    var body: some View {
        HStack(spacing: 7) { content }
            .font(.text(14)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background { if over { RoundedRectangle(cornerRadius: 6).fill(Ink.highlighter) } }
            .contentShape(Rectangle())
            .onHover { over = $0 }
    }
}

/// Puts the slip away first, and then does it: what it does may open a sheet.
private struct MoreChoice: PrimitiveButtonStyle {
    let close: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        Button {
            close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { configuration.trigger() }
        } label: {
            MoreLine { configuration.label }
        }
        .buttonStyle(.plain)
    }
}

private struct MoreTick: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            MarkView(mark: .tick, size: 12).opacity(configuration.isOn ? 1 : 0)
            configuration.label
        }
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

extension EnvironmentValues {
    /// On the slip behind ⋯, not in a right-click menu.
    fileprivate var onSlip: Bool { get { self[OnSlip.self] } set { self[OnSlip.self] = newValue } }
    private struct OnSlip: EnvironmentKey { static let defaultValue = false }
}

// MARK: - The page

/// Every form in the app: headings with a line under them, rows with fainter lines between, notes underneath.
struct PencilForm: FormStyle {
    func makeBody(configuration: Configuration) -> some View { Page(content: configuration.content) }

    private struct Page: View {
        let content: Configuration.Content
        @Environment(\.seaside) private var seaside
        var body: some View {
            if seaside {  // at the bottom of a short page, and after the last line of a long one
                GeometryReader { g in
                    scroll { VStack(spacing: 0) { sections; Spacer(minLength: 0); Sea() }.frame(minHeight: g.size.height) }
                }
            } else {
                scroll { sections }
            }
        }

        private var sections: some View {
            VStack(alignment: .leading, spacing: 24) {
                Group(sections: content) { sections in
                    ForEach(sections) { PencilSection(section: $0) }
                }
            }
            .padding(.horizontal, 30).padding(.vertical, 16)
            .frame(maxWidth: 680).frame(maxWidth: .infinity)
        }

        private func scroll(@ViewBuilder _ all: () -> some View) -> some View {
            ScrollView { all() }
                .scrollBounceBehavior(.basedOnSize)
                .mask { VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14) } }
                .labeledContentStyle(PencilRow())
                .toggleStyle(PencilToggle())
        }
    }
}

private struct PencilSection: View {
    let section: SectionConfiguration
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !section.header.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    section.header.font(.hand(20)).foregroundStyle(Ink.dark).accessibilityAddTraits(.isHeader)
                    Underline()
                }
                .padding(.bottom, 2)
            }
            ForEach(Array(section.content.enumerated()), id: \.element.id) { i, row in
                if i > 0 { Rule(width: 1, seed: UInt64(i + 20)).fill(Ink.paleLead).frame(height: 3) }
                row.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
            }
            if !section.footer.isEmpty {
                section.footer.font(.text(13)).foregroundStyle(Ink.soft).lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A page with one thing to say: a drawing, a title, a few words, and what to do next.
struct Poster<Drawing: View, Actions: View>: View {
    let title: String
    let text: String
    @ViewBuilder var drawing: Drawing
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 14) {
            drawing
            Text(title).font(.hand(30)).multilineTextAlignment(.center)
            Text(text).font(.text(15)).foregroundStyle(Ink.soft).multilineTextAlignment(.center).lineSpacing(2)
                .frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) { actions }.padding(.top, 8)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Puts a window or sheet on paper, with every control drawn in pencil. Only the window's own paper is `folded`, and ends at the sea.
    func onPaper(folded: Bool = false) -> some View {
        self.font(.text(15)).foregroundStyle(Ink.dark).tint(Ink.dark)
            .buttonStyle(.pencil).formStyle(PencilForm()).labelStyle(PencilLabel())
            .background(Paper(folded: folded))
            .environment(\.colorScheme, .light)
            .environment(\.seaside, folded)
    }
}
