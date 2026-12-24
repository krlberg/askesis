// Askesis: the paper, and the sea at the end of every page. Odysseus, tied to the mast so he can hear the sirens and still
// sail past them. The sun crosses the sky with your clock, and at night there's a moon.

import SwiftUI

// MARK: - Paper

/// A sheet with a little shade towards its edges. The window's own sheet has been folded into a hat once.
struct Paper: View {
    var folded = false
    var body: some View {
        Ink.paper.overlay(Ink.tooth.resizable(resizingMode: .tile))
            .overlay {
                Canvas { c, s in
                    let far = hypot(s.width, s.height) / 2
                    c.fill(Path(CGRect(origin: .zero, size: s)), with: .radialGradient(Gradient(stops: [.init(color: .clear, location: 0.55), .init(color: Ink.dark.opacity(0.045), location: 1)]),
                                                                                      center: CGPoint(x: s.width * 0.46, y: s.height * 0.42), startRadius: 0, endRadius: far))
                    if folded { creases(c, s) }
                    fibres(c, s)
                }
            }
            .ignoresSafeArea().accessibilityHidden(true)
    }

    /// The folds of a paper hat: down the middle, across, and two corners turned in. One side of a fold catches less light.
    private func creases(_ c: GraphicsContext, _ s: CGSize) {
        let top = CGPoint(x: s.width / 2, y: 0), across = s.height * 0.62
        for (a, b, dark) in [(top, CGPoint(x: s.width / 2, y: s.height), 0.022), (CGPoint(x: 0, y: across), CGPoint(x: s.width, y: across), 0.02),
                             (top, CGPoint(x: 0, y: s.width / 2), 0.022), (top, CGPoint(x: s.width, y: s.width / 2), 0.022)] {
            let l = max(1, hypot(b.x - a.x, b.y - a.y)), n = CGPoint(x: -(b.y - a.y) / l * 34, y: (b.x - a.x) / l * 34)
            var side = Path()
            side.addLines([a, b, CGPoint(x: b.x + n.x, y: b.y + n.y), CGPoint(x: a.x + n.x, y: a.y + n.y)])
            side.closeSubpath()
            c.fill(side, with: .linearGradient(Gradient(colors: [Ink.dark.opacity(dark), .clear]), startPoint: a, endPoint: CGPoint(x: a.x + n.x, y: a.y + n.y)))
            var edge = Path()
            edge.move(to: a); edge.addLine(to: b)
            c.stroke(edge, with: .color(.white.opacity(0.65)), lineWidth: 1)
        }
    }

    private func fibres(_ c: GraphicsContext, _ s: CGSize) {
        var dice = Dice(11), all = Path()
        for _ in 0..<70 {
            let p = CGPoint(x: dice.next() * 1400, y: dice.next() * 1100), a = dice.next() * 6.3, l = 4 + dice.next() * 9, bend = dice.around(4)
            guard p.x < s.width, p.y < s.height else { continue }  // they stay where they are when the window grows
            all.move(to: p)
            all.addQuadCurve(to: CGPoint(x: p.x + cos(a) * l, y: p.y + sin(a) * l), control: CGPoint(x: p.x + cos(a) * l / 2 + bend, y: p.y + sin(a) * l / 2 - bend))
        }
        c.stroke(all, with: .color(Ink.dark.opacity(0.1)), lineWidth: 0.6)
    }
}

// MARK: - The sea

extension EnvironmentValues {
    /// Forms on the window's own pages end at the sea. Sheets don't.
    var seaside: Bool { get { self[Seaside.self] } set { self[Seaside.self] = newValue } }
    private struct Seaside: EnvironmentKey { static let defaultValue = false }
}

/// A picture that moves. SwiftUI would redraw the whole page for every step; layers only have to be put somewhere else.
struct Sprite {
    let image: CGImage?, size: CGSize, middle: CGPoint  // the point it turns around, in points from its top left corner

    /// `draw` gets a page with its middle at 0, 0.
    init(_ size: CGSize, middle: CGPoint, draw: (CGContext) -> Void) {
        self.size = size; self.middle = middle
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { image = nil; return }
        c.translateBy(x: 0, y: size.height * 2); c.scaleBy(x: 2, y: -2)
        c.translateBy(x: middle.x, y: middle.y)
        draw(c)
        image = c.makeImage()
    }
}

extension CGContext {
    func fill(_ p: Path, _ colour: CGColor) { setFillColor(colour); addPath(p.cgPath); fillPath() }
    func line(_ p: Path, _ colour: CGColor, width: Double) { setStrokeColor(colour); setLineWidth(width); addPath(p.cgPath); strokePath() }
    /// What's drawn in `draw` stays inside `p`.
    func inside(_ p: Path, _ draw: () -> Void) { saveGState(); addPath(p.cgPath); clip(); draw(); restoreGState() }
}

/// A small stage for pictures that move: a few times a second, and not while nobody looks.
struct Stage: View {
    var every = 0.14
    let play: @MainActor (StageView, CGSize, Double) -> Void  // puts everything where it is at a moment, in seconds
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var window
    @State private var seen = true

    var body: some View {
        Layers(every: every, moving: !still && seen && (window != .inactive || isDemo), play: play)
            .onScrollVisibilityChange(threshold: 0.02) { seen = $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Layers: NSViewRepresentable {
        let every: Double, moving: Bool, play: @MainActor (StageView, CGSize, Double) -> Void
        func makeNSView(context: Context) -> StageView { StageView(every: every, play) }
        func updateNSView(_ v: StageView, context: Context) { v.moving = moving }
        static func dismantleNSView(_ v: StageView, coordinator: ()) { v.moving = false }
    }
}

final class StageView: NSView {
    fileprivate var moving = false {
        didSet {
            guard moving != oldValue else { return }
            timer?.invalidate(); timer = nil
            guard moving else { return }
            let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.show() } }
            t.tolerance = every / 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }
    private let every: Double, play: @MainActor (StageView, CGSize, Double) -> Void
    private var timer: Timer?
    private var used: [String: CALayer] = [:], there = Set<String>()

    fileprivate init(every: Double, _ play: @escaping @MainActor (StageView, CGSize, Double) -> Void) {
        self.every = every; self.play = play
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); show() }

    private func show() {
        guard bounds.width > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        there = []
        play(self, bounds.size, Date().timeIntervalSinceReferenceDate)
        for (name, l) in used { l.isHidden = !there.contains(name) }
        CATransaction.commit()
    }

    /// `z` is how near it is.
    func put(_ name: String, _ s: Sprite, _ x: Double, _ y: Double, z: Double = 0, turn: Double = 0, size: Double = 1, opacity: Double = 1) {
        let l = used[name] ?? {
            let l = CALayer()
            l.contentsScale = 2; l.zPosition = z
            layer?.addSublayer(l); used[name] = l
            return l
        }()
        there.insert(name)
        if l.contents as AnyObject? !== s.image { l.contents = s.image }
        l.bounds = CGRect(origin: .zero, size: s.size)
        l.anchorPoint = CGPoint(x: s.middle.x / s.size.width, y: s.middle.y / s.size.height)
        l.position = CGPoint(x: x, y: y)
        l.setAffineTransform(CGAffineTransform(rotationAngle: turn).scaledBy(x: size, y: size))
        l.opacity = Float(opacity)
    }
}

/// The clock on the wall decides where everything is, so the ship has sailed on when you come back.
struct Sea: View {
    private static let height = 150.0
    var body: some View { Stage { stage, size, t in stage.sea(size, t) }.frame(height: Self.height).frame(maxWidth: .infinity) }
}

private extension StageView {
    func sea(_ size: CGSize, _ t: Double) {
        let w = size.width, h = size.height, horizon = h * 0.56
        func across(_ secs: Double, _ from: Double = 0, room: Double) -> Double { (t / secs + from).truncatingRemainder(dividingBy: 1) * (w + 2 * room) - room }

        let clock = Calendar.current.dateComponents([.hour, .minute], from: Date()), hour = Double(clock.hour ?? 12) + Double(clock.minute ?? 0) / 60
        let day = hour >= 6 && hour < 20, along = day ? (hour - 6) / 14 : (hour + 4).truncatingRemainder(dividingBy: 24) / 10
        put(day ? "sun" : "moon", day ? Drawings.sun : Drawings.moon, w * (0.08 + 0.84 * along), horizon - 14 - sin(along * .pi) * h * 0.27, z: 1)
        if !day {
            for (i, p) in [(0.2, 0.12), (0.37, 0.3), (0.55, 0.08), (0.71, 0.24), (0.9, 0.14)].enumerated() {
                put("star\(i)", Drawings.star, w * p.0, h * p.1, z: 0, size: i % 2 == 0 ? 0.7 : 1, opacity: 0.55 + 0.45 * sin(t * 1.3 + Double(i) * 2))
            }
        }
        put("cloud0", Drawings.cloud, across(364, room: 70), h * 0.2, z: 2)
        put("cloud1", Drawings.cloud, across(560, 0.55, room: 70), h * 0.34, z: 2, size: 0.75)
        for i in 0...Int(w / Drawings.wide) { put("horizon\(i)", Drawings.horizon, Double(i) * Drawings.wide, horizon, z: 3) }
        put("hills", Drawings.hills, w * 0.7, horizon, z: 3)
        put("island", Drawings.island, 30, horizon + 3, z: 4)
        for (i, (x, y, k)) in [(74.0, -29.0, 1.0), (84, -24, 0.78), (2, -30, 0.85)].enumerated() {
            put("cypress\(i)", Drawings.cypress, 30 + x, horizon + 3 + y, z: 5, turn: sin(t * 0.8) * 0.03 + sin(t * 0.8 + x) * 0.015, size: k)
        }
        // Five rows of waves, closer together far away. Each slides to and fro in its own time.
        for r in 0..<5 {
            let near = Double(r) / 4, slide = sin(t * (0.5 - near * 0.12) + Double(r) * 1.7) * (4 + near * 8) - 14
            for i in 0...Int((w + 28) / Drawings.wide) {
                put("wave\(r) \(i)", Drawings.waves[r], slide + Double(i) * Drawings.wide, horizon + 8 + near * near * 38 + near * 10 + sin(t * 0.7 + Double(r)) * 1.2, z: r < 2 ? 6 : 8)
            }
        }
        // The oars go together: six drawings, there and back.
        let stroke = Int(t * 1.7 / (2 * .pi) * 10) % 10
        put("ship", Drawings.ships[stroke > 5 ? 10 - stroke : stroke], across(240, room: 80), horizon + 17 + sin(t * 0.9) * 1.5, z: 7, turn: sin(t * 0.9 + 0.8) * 0.035)
        for (k, secs) in [(0.0, 34.0), (0.12, 34), (0.6, 47)] {
            let beat = (t * 1.1 + k * 9).truncatingRemainder(dividingBy: 6)  // two beats, then it glides
            let wings = beat < 2 ? [2, 3, 4, 3, 2, 1, 0, 1][Int(beat * 8) % 8] : 2
            put("gull\(k)", Drawings.gulls[wings], w - across(secs, k, room: 60), h * (0.2 + k * 0.25) + sin(t * 0.4 + k * 20) * 6, z: 9, size: k == 0 ? 1 : 0.75)
        }
    }
}

/// z z z
struct Snores: View {
    let size: CGFloat
    var body: some View {
        Stage { stage, s, t in
            for k in 0..<3 {
                let p = (t / 4.2 + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                stage.put("z\(k)", Drawings.z, s.width * (0.2 + p * 0.55) + sin(p * 9) * s.width * 0.04, s.height * (0.88 - p * 0.76), size: s.width / 75 * (0.6 + p * 0.7), opacity: min(1, min(p * 6, (1 - p) * 2.5)) * 0.8)
            }
        }
        .frame(width: size * 3, height: size * 4)
    }
}

/// The pencil that's working on a puzzle. Its point is in the bottom left corner.
struct Scribbling: View {
    var body: some View {
        Stage(every: 0.12) { stage, s, t in
            let k = sin(t * 11)
            stage.put("pencil", Drawings.pencil, 3 - k * 1.6, s.height - 4 + k * 2.6)
        }
        .frame(width: 24, height: 26)
    }
}

/// Each drawn once, in ink that lets the paper through.
@MainActor private enum Drawings {
    static let wide = 900.0  // the horizon and the waves come in lengths of this
    private static func ink(_ hex: UInt32, _ alpha: Double) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: alpha)
    }
    private static let lead = ink(0x262628, 0.62), pale = ink(0x262628, 0.34), paper = ink(0xFBFBFB, 1)

    nonisolated private static func lines(_ name: String, width: Double = 1.2, wobble: Double = 0.5, curved: Bool = true, _ all: [[Double]]) -> Path {
        var p = Path()
        for (i, l) in all.enumerated() { p.addPath(Stroke.ribbon(Stroke.through(l.pairs, curved: curved), width: width, seed: name.seed &+ UInt64(i), wobble: wobble)) }
        return p
    }

    static let z = Sprite(CGSize(width: 30, height: 30), middle: CGPoint(x: 15, y: 15)) { g in
        g.fill(lines("z", width: 2.4, wobble: 0.3, curved: false, [[-7, -7, 7, -7.6, -7, 7, 7.6, 6.4]]), ink(0x262628, 1))
    }

    static let pencil = Sprite(CGSize(width: 20, height: 20), middle: CGPoint(x: 1, y: 19)) { g in
        let edge = [0.0, 0, 1.6, -5.4, 11.4, -15.6, 15.6, -11.6, 5.4, -1.4, 0, 0]
        var whole = Path()
        whole.addLines(edge.pairs)
        g.fill(whole, paper)
        g.fill(lines("pencil", width: 1.3, wobble: 0.15, curved: false, [edge, [1.6, -5.4, 5.4, -1.4], [9.6, -13.8, 13.8, -9.8], [3.6, -3.6, 11.8, -11.8]]), ink(0x3F78BD, 1))
    }

    static let sun = Sprite(CGSize(width: 60, height: 60), middle: CGPoint(x: 30, y: 30)) { g in
        let box = CGRect(x: -13, y: -13, width: 26, height: 26)
        g.inside(Path(ellipseIn: box.offsetBy(dx: 1.5, dy: 1))) { g.fill(Hatch(gap: 2.4, width: 2.2, seed: 9).path(in: box.insetBy(dx: -2, dy: -2)), ink(0xFFD53A, 0.85)) }
        g.fill(MarkShape(mark: .circle, seed: 4).path(in: box.insetBy(dx: -3, dy: -3)), lead)
        g.fill(lines("rays", width: 1.1, curved: false, (0..<9).map { k in
            let a = Double(k) / 9 * 2 * .pi + 0.2, r = k % 2 == 0 ? 25.0 : 22
            return [cos(a) * 18, sin(a) * 18, cos(a) * r, sin(a) * r]
        }), pale)
    }

    static let moon = Sprite(CGSize(width: 40, height: 40), middle: CGPoint(x: 20, y: 20)) { g in
        g.fill(lines("moon", width: 1.4, [[4, -13, -6, -10, -11, 0, -6, 10, 4, 13], [4, -13, -2, -6, -3, 1, 0, 8, 4, 13]]), lead)
        g.fill(lines("moonshade", width: 1, [[-9, -4, -4, -8], [-10, 1, -3, -6], [-8, 6, -3, 0], [-5, 9, -1, 5]]), pale)
    }

    static let star = Sprite(CGSize(width: 12, height: 12), middle: CGPoint(x: 6, y: 6)) { g in
        g.fill(lines("star", width: 1.1, [[0, -4, 0, 4], [-4, 0, 4, 0]]), lead)
    }

    static let cloud = Sprite(CGSize(width: 76, height: 32), middle: CGPoint(x: 38, y: 18)) { g in
        g.fill(lines("cloud", width: 1.2, [[-30, 6, -34, -1, -24, -5, -18, -12, -6, -12, 2, -6, 12, -10, 22, -5, 24, 2, 32, 6], [-22, 9, 0, 8, 20, 9.5]]), pale)
    }

    /// Not quite in one go.
    static let horizon = Sprite(CGSize(width: wide, height: 8), middle: CGPoint(x: 0, y: 4)) { g in
        for (a, b) in [(0.0, 282.0), (296, 500), (510, 764), (780, 900)] {
            g.fill(Rule(width: 1.1, seed: UInt64(a) + 3).path(in: CGRect(x: a, y: -2, width: b - a, height: 4)), pale)
        }
    }

    static let hills = Sprite(CGSize(width: 132, height: 26), middle: CGPoint(x: 64, y: 22)) { g in
        g.fill(lines("hills", width: 1.1, [[-60, 0, -40, -8, -26, -10, -12, -4, 4, -15, 22, -17, 40, -6, 62, 0]]), pale)
        g.fill(lines("hillshade", width: 0.9, [[12, -13, 6, -2], [20, -14, 13, -2], [27, -12, 20, -2], [34, -8, 28, -2], [-28, -8, -33, -2], [-21, -7, -26, -2]]), pale)
    }

    /// Home: a hill with a temple. Its cypresses move, so they're drawn on their own.
    static let island = Sprite(CGSize(width: 190, height: 96), middle: CGPoint(x: 46, y: 80)) { g in
        let top = [-40.0, 6, -20, -22, 14, -34, 62, -34, 92, -20, 118, -4, 134, 5]
        var land = Path()
        land.addLines(Stroke.through(top.pairs, curved: true))
        land.closeSubpath()
        g.fill(land, paper)
        g.fill(lines("land", width: 1.5, [top, [-30, 7, 20, 9, 70, 7, 134, 6]]), lead)
        g.fill(lines("landshade", width: 1, (0..<11).map { k in let x = 62 + Double(k) * 6; return [x, -31 + Double(k) * 2.9, x - 11, -14 + Double(k) * 1.8] }), pale)
        g.fill(lines("temple", width: 1.3, wobble: 0.3, curved: false, [
            [16, -36, 58, -36], [18, -39, 56, -39], [17, -58, 57, -58], [15, -61, 37, -72, 59, -61, 15, -61],
            [21, -40, 21, -57], [28, -40, 28, -57], [35, -40, 35, -57], [42, -40, 42, -57], [49, -40, 49, -57], [54, -40, 54, -57]]), lead)
        g.fill(lines("templeshade", width: 1, [[44, -41, 47, -56], [50, -41, 53, -56], [37, -41, 40, -56], [46, -62, 50, -65], [41, -62, 46, -67]]), pale)
    }

    static let cypress = Sprite(CGSize(width: 16, height: 38), middle: CGPoint(x: 8, y: 35)) { g in
        g.fill(lines("cypress", width: 1.2, [[0, 0, 0, -6], [0, -5, -5, -10, -4, -20, 0, -32, 4, -20, 5, -10, 0, -5], [-2, -9, -1, -24], [1, -8, 1, -27], [3, -10, 2, -20]]), lead)
    }

    static let waves = (0..<5).map { r in
        Sprite(CGSize(width: wide, height: 24), middle: CGPoint(x: 0, y: 12)) { g in
            let near = Double(r) / 4, long = 13 + near * 22
            var dice = Dice(UInt64(r) + 40), p = Path(), x = dice.next() * long
            while x + long * 1.4 < wide {
                if dice.next() < 0.62 {
                    let l = long * (0.8 + dice.next() * 0.6), up = 1.6 + near * 3.2, y = dice.around(1.5 + near * 3)
                    p.addPath(Stroke.ribbon(Stroke.through([x, y, x + l * 0.28, y - up, x + l * 0.55, y, x + l * 0.8, y - up * 0.8, x + l, y].pairs, curved: true), width: 0.9 + near * 0.6, seed: UInt64(x + 100), wobble: 0.3))
                }
                x += long * (1.1 + dice.next())
            }
            g.fill(p, r < 2 ? pale : lead)
        }
    }

    static let ships = (0...5).map { k in
        Sprite(CGSize(width: 92, height: 80), middle: CGPoint(x: 45, y: 60)) { g in
            let keel = [-37.0, -15, -33, -3, -20, 5, 2, 7, 24, 4, 34, -5, 40, -19]
            var body = Path()
            body.addLines(Stroke.through(keel.pairs, curved: true) + [CGPoint(x: 30, y: -7), CGPoint(x: -28, y: -6)]); body.closeSubpath()
            let full = 2.4 + Double(k) * 0.4  // the wind in the sail
            var sail = Path()
            sail.move(to: CGPoint(x: -17, y: -46)); sail.addLine(to: CGPoint(x: 18, y: -46))
            sail.addQuadCurve(to: CGPoint(x: 17, y: -19), control: CGPoint(x: 18 + full * 2.4, y: -32))
            sail.addQuadCurve(to: CGPoint(x: -18, y: -19), control: CGPoint(x: 0, y: -15 - full))
            sail.addQuadCurve(to: CGPoint(x: -17, y: -46), control: CGPoint(x: -18 + full * 2.4, y: -32))
            g.fill(body, paper); g.fill(sail, paper)
            g.inside(sail) { for k in 0..<3 { g.fill(Hatch(gap: 2.2, width: 1.8, seed: UInt64(k) + 60).path(in: CGRect(x: -14 + Double(k) * 13, y: -48, width: 6, height: 32)), ink(0xD0574B, 0.6)) } }
            g.line(sail, lead, width: 1.2)
            g.fill(lines("hull", width: 1.5, wobble: 0.3, [keel, [-32, -6, -10, -4, 12, -4, 31, -7], [-30, -2, 0, 1, 30, -2], [40, -19, 41, -24, 37, -25], [-37, -15, -40, -21, -36, -25, -33, -21]]), lead)
            g.fill(lines("mast", width: 1.6, wobble: 0.2, curved: false, [[0, -5, 0, -54], [-20, -47, 21, -47]]), lead)
            g.fill(lines("ropes", width: 0.8, wobble: 0.2, curved: false, [[0, -54, 36, -14], [0, -54, -33, -14]]), pale)
            // him, and what holds him
            g.fill(lines("odysseus", width: 1.3, wobble: 0.1, [[3.4, -15, 1.4, -16.6, 3.2, -18.4, 5, -16.6, 3.4, -15], [3.2, -14.6, 3.6, -5]]), lead)
            g.fill(lines("bonds", width: 1, wobble: 0.1, curved: false, [[-2.4, -12, 5.6, -12.6], [-2.4, -9.6, 5.6, -10]]), ink(0xB02A20, 0.8))
            for i in 0..<6 {
                g.saveGState()
                g.translateBy(x: -20 + Double(i) * 8, y: 0); g.rotate(by: 0.13 + Double(k) * 0.088)
                g.fill(lines("oar", width: 1.1, wobble: 0.1, curved: false, [[0, 0, 0, 13]]), lead)
                g.restoreGState()
            }
        }
    }

    static let gulls = (0..<5).map { k in
        Sprite(CGSize(width: 24, height: 20), middle: CGPoint(x: 12, y: 12)) { g in
            let up = [-1.0, -0.5, 0.25, 0.6, 1][k]
            g.fill(Stroke.ribbon(Stroke.through([-9, -3 - up * 4, -4, -4 - up * 2, 0, 0, 4, -4 - up * 2, 9, -3 - up * 4].pairs, curved: true), width: 1.4, seed: 5, wobble: 0.1), lead)
        }
    }
}

private extension Array where Element == Double {
    var pairs: [CGPoint] { stride(from: 0, to: count - 1, by: 2).map { CGPoint(x: self[$0], y: self[$0 + 1]) } }
}
