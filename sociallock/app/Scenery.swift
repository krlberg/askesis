// Askesis: the paper, and the sea at the end of every page. Odysseus, tied to the mast so he can hear the sirens and still
// sail past them. The sun crosses the sky with your clock, and at night there's a moon.

import SwiftUI

// MARK: - Paper

/// Records when the app session started so a second faint coffee ring appears after 45 min open.
private enum PaperSession {
    static let start = Date()
}

/// A sheet with a little shade towards its edges. The window's own sheet has been folded into a hat once.
struct Paper: View {
    var folded = false
    @Environment(\.paperTab) private var paperTab
    @Environment(\.lockProgress) private var lockProgress
    @Environment(\.draftingMode) private var draftingMode
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.periodic(from: .now, by: 300)) { context in
            let warmth = PaperMood.baseColor(for: context.date)
            let twoRings = context.date.timeIntervalSince(PaperSession.start) >= 45 * 60
            warmth
                .overlay(tabWash.opacity(folded ? 1 : 0.35))
                .overlay(Ink.tooth.resizable(resizingMode: .tile))
                .overlay {
                    if folded {
                        StaticPaperDetails(twoRings: twoRings, drafting: draftingMode).equatable()
                        if let p = lockProgress {
                            Canvas { c, s in lockMargin(c, s, progress: p) }
                        }
                    }
                    Canvas { c, s in
                        let far = hypot(s.width, s.height) / 2
                        c.fill(Path(CGRect(origin: .zero, size: s)), with: .radialGradient(Gradient(stops: [.init(color: .clear, location: 0.55), .init(color: Ink.dark.opacity(0.045), location: 1)]),
                                                                                          center: CGPoint(x: s.width * 0.46, y: s.height * 0.42), startRadius: 0, endRadius: far))
                        fibres(c, s)
                    }
                }
                .overlay {
                    if folded && !still { PaperLight() }
                }
                .animation(.smooth(duration: 0.45), value: paperTab)
                .animation(.smooth(duration: 0.35), value: draftingMode)
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }

    /// Subtle per-tab accent wash: graphite stays dominant, just a whisper of different paper stock.
    private var tabWash: some View {
        let tint: Color = switch paperTab {
        case "mac": Color(hex: 0xD7E6F5, opacity: 0.13)         // cool blueprint tint
        case "iphone", "ipad": Color(hex: 0xEEE3CC, opacity: 0.24) // subtle parchment
        default: Color(hex: 0xF5EBD6, opacity: 0.16)            // warm ivory
        }
        return LinearGradient(colors: [tint, .clear, tint.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Subtle vertical progress hairline in the right margin showing how close the seal is to unlocking.
    private func lockMargin(_ c: GraphicsContext, _ s: CGSize, progress: Double) {
        let p = max(0, min(1, progress))
        let x = s.width - 6, top: CGFloat = 78, bottom = s.height - 156
        guard bottom > top + 40 else { return }
        let span = bottom - top, filledY = bottom - span * CGFloat(p)

        var track = Path()
        track.move(to: CGPoint(x: x, y: top))
        track.addLine(to: CGPoint(x: x, y: bottom))
        c.stroke(track, with: .color(Ink.dark.opacity(0.08)), lineWidth: 1.1)

        if p > 0 {
            var filled = Path()
            filled.move(to: CGPoint(x: x, y: bottom))
            filled.addLine(to: CGPoint(x: x, y: filledY))
            c.stroke(filled, with: .color(Color(hex: 0xC8963E, opacity: 0.55)), lineWidth: 1.8)

            let d: CGFloat = 3.2
            var diamond = Path()
            diamond.addLines([CGPoint(x: x, y: filledY - d), CGPoint(x: x + d, y: filledY), CGPoint(x: x, y: filledY + d), CGPoint(x: x - d, y: filledY)])
            diamond.closeSubpath()
            c.fill(diamond, with: .color(Color(hex: 0xC8963E, opacity: 0.75)))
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

/// Click a doodle in the margin and he has something to say. Over the page: a list would keep the clicks from the paper.
struct MarginNotes: View {
    @State private var note: String?

    var body: some View {
        DoodleHotspots { n in withAnimation(.easeOut(duration: 0.25)) { note = n } }
            .overlay(alignment: .bottom) {
                if let note {
                    Text(note)
                        .font(.hand(15)).foregroundStyle(Ink.dark).multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background { RoundedRectangle(cornerRadius: 10).fill(PaperMood.now.opacity(0.94)) }
                        .padding(.horizontal, 40).padding(.bottom, 14)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .task(id: note) {
                guard note != nil else { return }
                try? await Task.sleep(for: .seconds(4.5))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.4)) { note = nil } }
            }
            .ignoresSafeArea().accessibilityHidden(true)
    }
}

/// Tiny invisible click targets strictly over the outer margin doodles (never touches form controls).
private struct DoodleHotspots: View {
    let pick: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                if h > 260 {
                    spot("“First say to yourself what you would be.”", x: w - 16, y: 136)
                }
                if h > 420 {
                    spot("“If a man knows not to which port he sails, no wind is favorable.”", x: w - 15, y: h * 0.56)
                }
                if h > 520 {
                    spot("“No great thing is created suddenly.”", x: w - 15, y: h * 0.72)
                }
                if h > 360 {
                    spot("“Time is what we want most, yet spend worst.”", x: 14, y: h * 0.36)
                }
                if h > 480 {
                    spot("“Tie yourself to the mast while your head is clear.”", x: 14, y: h - 94)
                }
            }
        }
    }

    private func spot(_ quote: String, x: CGFloat, y: CGFloat) -> some View {
        Button { pick(quote) } label: { Color.clear.frame(width: 24, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).focusable(false)
            .position(x: x, y: y)
    }
}

/// Static folded-paper artwork cached independently of tab/progress changes so nothing is re-stroked unnecessarily.
private struct StaticPaperDetails: View, Equatable {
    let twoRings: Bool
    let drafting: Bool

    var body: some View {
        Canvas { c, s in
            if drafting { draftingGrid(c, s) }
            watercolourAndCoffee(c, s)
            creases(c, s)
            wornEdges(c, s)
            binderHoles(c, s)
            marginDoodles(c, s)
        }
    }

    /// Hidden ⇧⌘E drafting/blueprint sheet overlay.
    private func draftingGrid(_ c: GraphicsContext, _ s: CGSize) {
        let step: CGFloat = 24
        var grid = Path()
        var x = step
        while x < s.width {
            grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: s.height))
            x += step
        }
        var y = step
        while y < s.height {
            grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: s.width, y: y))
            y += step
        }
        c.stroke(grid, with: .color(Color(hex: 0x3F78BD, opacity: 0.085)), lineWidth: 0.6)
        // Subtle center drafting crosshair
        var cross = Path()
        cross.move(to: CGPoint(x: s.width / 2 - 14, y: s.height * 0.5)); cross.addLine(to: CGPoint(x: s.width / 2 + 14, y: s.height * 0.5))
        cross.move(to: CGPoint(x: s.width / 2, y: s.height * 0.5 - 14)); cross.addLine(to: CGPoint(x: s.width / 2, y: s.height * 0.5 + 14))
        c.stroke(cross, with: .color(Color(hex: 0x3F78BD, opacity: 0.16)), lineWidth: 0.8)
    }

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

    private func wornEdges(_ c: GraphicsContext, _ s: CGSize) {
        let edgeDepth: CGFloat = 22
        let topG = Gradient(colors: [Ink.dark.opacity(0.032), .clear])
        c.fill(Path(CGRect(x: 0, y: 0, width: s.width, height: edgeDepth)), with: .linearGradient(topG, startPoint: .zero, endPoint: CGPoint(x: 0, y: edgeDepth)))
        c.fill(Path(CGRect(x: 0, y: s.height - edgeDepth, width: s.width, height: edgeDepth)), with: .linearGradient(topG, startPoint: CGPoint(x: 0, y: s.height), endPoint: CGPoint(x: 0, y: s.height - edgeDepth)))
        c.fill(Path(CGRect(x: 0, y: 0, width: edgeDepth, height: s.height)), with: .linearGradient(topG, startPoint: .zero, endPoint: CGPoint(x: edgeDepth, y: 0)))
        c.fill(Path(CGRect(x: s.width - edgeDepth, y: 0, width: edgeDepth, height: s.height)), with: .linearGradient(topG, startPoint: CGPoint(x: s.width, y: 0), endPoint: CGPoint(x: s.width - edgeDepth, y: 0)))
        let cornerR = min(90, s.width * 0.14)
        for pt in [CGPoint(x: s.width, y: 0), CGPoint(x: s.width, y: s.height), CGPoint(x: 0, y: s.height)] {
            c.fill(Path(ellipseIn: CGRect(x: pt.x - cornerR, y: pt.y - cornerR, width: cornerR * 2, height: cornerR * 2)),
                   with: .radialGradient(Gradient(colors: [Color(hex: 0x8F7E62, opacity: 0.048), .clear]), center: pt, startRadius: 0, endRadius: cornerR))
        }
    }

    private func binderHoles(_ c: GraphicsContext, _ s: CGSize) {
        let marginX: CGFloat = 30
        var marginLine = Path()
        marginLine.move(to: CGPoint(x: marginX, y: 0))
        marginLine.addLine(to: CGPoint(x: marginX, y: s.height))
        c.stroke(marginLine, with: .color(Color(hex: 0xB87B72, opacity: 0.09)), lineWidth: 0.8)
        let holeX: CGFloat = 13.5, r: CGFloat = 5.2
        let count = max(3, min(8, Int(s.height / 140)))
        let step = s.height / CGFloat(count + 1)
        for i in 1...count {
            let cy = step * CGFloat(i)
            let rect = CGRect(x: holeX - r, y: cy - r, width: r * 2, height: r * 2)
            c.fill(Path(ellipseIn: rect), with: .radialGradient(Gradient(colors: [Ink.dark.opacity(0.065), Ink.dark.opacity(0.02)]), center: CGPoint(x: holeX - 1.2, y: cy - 1.2), startRadius: 0, endRadius: r * 1.15))
            c.stroke(Path(ellipseIn: rect), with: .color(Ink.dark.opacity(0.09)), lineWidth: 0.7)
            var rim = Path()
            rim.addArc(center: CGPoint(x: holeX, y: cy), radius: r + 0.6, startAngle: .degrees(10), endAngle: .degrees(140), clockwise: false)
            c.stroke(rim, with: .color(.white.opacity(0.55)), lineWidth: 0.8)
        }
    }

    private func watercolourAndCoffee(_ c: GraphicsContext, _ s: CGSize) {
        let washCenter = CGPoint(x: s.width - 36, y: 42)
        c.fill(Path(ellipseIn: CGRect(x: washCenter.x - 190, y: washCenter.y - 140, width: 380, height: 280)),
               with: .radialGradient(Gradient(stops: [.init(color: Color(hex: 0xC9A875, opacity: 0.055), location: 0),
                                                      .init(color: Color(hex: 0xD8BC8E, opacity: 0.025), location: 0.55),
                                                      .init(color: .clear, location: 1)]),
                                     center: washCenter, startRadius: 0, endRadius: 190))
        let ringCenter = CGPoint(x: s.width - 28, y: min(175, s.height * 0.24))
        let baseR: CGFloat = 34
        var ring = Path()
        var dice = Dice(77)
        let steps = 40
        for i in 0...steps {
            let a = Double(i) / Double(steps) * 2 * .pi
            let r = baseR + dice.around(1.6) + sin(a * 3) * 1.4
            let pt = CGPoint(x: ringCenter.x + cos(a) * r, y: ringCenter.y + sin(a) * r)
            if i == 0 { ring.move(to: pt) } else { ring.addLine(to: pt) }
        }
        ring.closeSubpath()
        c.stroke(ring, with: .color(Color(hex: 0x9E7B4F, opacity: 0.06)), lineWidth: 2.6)
        c.stroke(ring, with: .color(Color(hex: 0x8A673B, opacity: 0.045)), lineWidth: 0.8)
        if twoRings {
            let secondCenter = CGPoint(x: s.width - 42, y: min(192, s.height * 0.24) + 18)
            var ring2 = Path()
            var dice2 = Dice(91)
            for i in 0...steps {
                let a = Double(i) / Double(steps) * 2 * .pi
                let r = (baseR - 3) + dice2.around(1.5) + cos(a * 2) * 1.1
                let pt = CGPoint(x: secondCenter.x + cos(a) * r, y: secondCenter.y + sin(a) * r)
                if i == 0 { ring2.move(to: pt) } else { ring2.addLine(to: pt) }
            }
            ring2.closeSubpath()
            c.stroke(ring2, with: .color(Color(hex: 0x9E7B4F, opacity: 0.045)), lineWidth: 2.0)
        }
    }

    private func marginDoodles(_ c: GraphicsContext, _ s: CGSize) {
        let ink = Ink.dark.opacity(0.095)
        if s.height > 260 {
            var m = Path()
            let mx = s.width - 22, my: CGFloat = 108, u: CGFloat = 4.5
            m.move(to: CGPoint(x: mx, y: my))
            for k in 0..<3 {
                let y = my + CGFloat(k) * (u * 4)
                m.addLines([
                    CGPoint(x: mx + u * 2, y: y), CGPoint(x: mx + u * 2, y: y + u * 2.5),
                    CGPoint(x: mx + u * 0.6, y: y + u * 2.5), CGPoint(x: mx + u * 0.6, y: y + u * 1.3),
                    CGPoint(x: mx + u * 1.3, y: y + u * 1.3), CGPoint(x: mx + u * 1.3, y: y + u * 3.4),
                    CGPoint(x: mx, y: y + u * 3.4), CGPoint(x: mx, y: y + u * 4),
                ])
            }
            c.stroke(m, with: .color(ink), lineWidth: 0.8)
        }
        if s.height > 420 {
            let cx = s.width - 15, cy = s.height * 0.56, r: CGFloat = 7
            var compass = Path()
            compass.addEllipse(in: CGRect(x: cx - r * 0.45, y: cy - r * 0.45, width: r * 0.9, height: r * 0.9))
            compass.move(to: CGPoint(x: cx, y: cy - r)); compass.addLine(to: CGPoint(x: cx, y: cy + r))
            compass.move(to: CGPoint(x: cx - r, y: cy)); compass.addLine(to: CGPoint(x: cx + r, y: cy))
            c.stroke(compass, with: .color(ink), lineWidth: 0.75)
        }
        if s.height > 520 {
            let ox = s.width - 15, oy = s.height * 0.72
            var sprig = Path()
            sprig.move(to: CGPoint(x: ox, y: oy + 16))
            sprig.addQuadCurve(to: CGPoint(x: ox - 1, y: oy - 16), control: CGPoint(x: ox + 3, y: oy))
            for dy in [-9.0, -2.0, 5.0] {
                sprig.move(to: CGPoint(x: ox, y: oy + CGFloat(dy)))
                sprig.addQuadCurve(to: CGPoint(x: ox - 6, y: oy + CGFloat(dy) - 4), control: CGPoint(x: ox - 4, y: oy + CGFloat(dy) + 1))
                sprig.move(to: CGPoint(x: ox, y: oy + CGFloat(dy) + 2))
                sprig.addQuadCurve(to: CGPoint(x: ox + 6, y: oy + CGFloat(dy) - 2), control: CGPoint(x: ox + 4, y: oy + CGFloat(dy) + 3))
            }
            c.stroke(sprig, with: .color(ink), lineWidth: 0.75)
        }
        if s.height > 360 {
            let hx: CGFloat = 14, hy = s.height * 0.36
            var hg = Path()
            hg.addLines([CGPoint(x: hx - 4.5, y: hy - 6), CGPoint(x: hx + 4.5, y: hy - 6),
                         CGPoint(x: hx - 4.5, y: hy + 6), CGPoint(x: hx + 4.5, y: hy + 6),
                         CGPoint(x: hx - 4.5, y: hy - 6)])
            c.stroke(hg, with: .color(ink), lineWidth: 0.7)
        }
        if s.height > 480 {
            let wx: CGFloat = 8, wy = s.height - 96
            var w = Path()
            for r in 0..<2 {
                let y = wy + CGFloat(r) * 5
                w.move(to: CGPoint(x: wx, y: y))
                w.addCurve(to: CGPoint(x: wx + 15, y: y), control1: CGPoint(x: wx + 5, y: y - 3), control2: CGPoint(x: wx + 10, y: y + 3))
            }
            c.stroke(w, with: .color(ink), lineWidth: 0.75)
        }
    }
}

/// Time-of-day paper warmth: cool crisp morning → neutral midday → warm cream dusk → candlelit ivory night (never dark mode).
enum PaperMood {
    static func baseColor(for date: Date) -> Color {
        let c = rgb(for: date)
        return Color(.sRGB, red: c.0, green: c.1, blue: c.2)
    }
    static var now: Color { baseColor(for: Date()) }
    /// Goes up every half hour: then what's tinted is tinted again.
    static var hour: Int { Int(Date().timeIntervalSince1970 / 1800) }

    /// A drawing on this hour's paper: its white parts are the paper, not brighter than it.
    static func tinted(_ image: CGImage) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return image }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height), p = rgb(for: Date())
        c.draw(image, in: all)
        guard let bytes = c.data?.assumingMemoryBound(to: UInt8.self) else { return image }
        let scale = [p.2, p.1, p.0].map { part in (0..<256).map { UInt8(Double($0) * min(1, part / 0.984)) } }  // blue, green, red
        for y in 0..<image.height {
            let row = bytes + y * c.bytesPerRow
            for x in 0..<image.width where row[x * 4 + 3] > 0 {
                for k in 0..<3 { row[x * 4 + k] = scale[k][Int(row[x * 4 + k])] }
            }
        }
        return c.makeImage() ?? image
    }

    /// The same for the pictures of the sea, each tinted once.
    @MainActor static func sprite(_ image: CGImage) -> CGImage {
        if hour != spritesOf { sprites = [:]; spritesOf = hour }
        if let done = sprites[ObjectIdentifier(image)] { return done }
        let new = tinted(image)
        sprites[ObjectIdentifier(image)] = new
        return new
    }
    @MainActor private static var sprites: [ObjectIdentifier: CGImage] = [:]
    @MainActor private static var spritesOf = 0

    private static func rgb(for date: Date) -> (Double, Double, Double) {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = Double(comp.hour ?? 12) + Double(comp.minute ?? 0) / 60.0
        let stops: [(Double, Double, Double, Double)] = [
            (0,  0.945, 0.933, 0.905), // quiet candlelit ivory night
            (5,  0.948, 0.938, 0.916), // pre-dawn
            (8,  0.958, 0.972, 0.986), // cool crisp morning
            (12, 0.984, 0.984, 0.984), // neutral midday (Ink.paper)
            (16, 0.982, 0.978, 0.968), // soft afternoon
            (19, 0.973, 0.949, 0.906), // warm cream dusk
            (22, 0.952, 0.939, 0.912), // quiet candlelit evening
            (24, 0.945, 0.933, 0.905), // midnight wrap
        ]
        var a = stops[0], b = stops[1]
        for i in 0..<(stops.count - 1) {
            if hour >= stops[i].0 && hour <= stops[i + 1].0 { a = stops[i]; b = stops[i + 1]; break }
        }
        let t = (hour - a.0) / max(0.001, b.0 - a.0)
        let s = t * t * (3 - 2 * t)
        return (a.1 + (b.1 - a.1) * s, a.2 + (b.2 - a.2) * s, a.3 + (b.3 - a.3) * s)
    }
}

/// Pure CALayer desk-lamp highlight that follows the cursor softly over the paper.
/// Throttled with implicit animations disabled so mouse moves stay ultra-lightweight.
private struct PaperLight: NSViewRepresentable {
    func makeNSView(context: Context) -> PaperLightView { PaperLightView() }
    func updateNSView(_ nsView: PaperLightView, context: Context) {}
    static func dismantleNSView(_ v: PaperLightView, coordinator: ()) { v.forget() }
}

private final class PaperLightView: NSView {
    private let glow = CAGradientLayer()
    private var area: NSTrackingArea?
    private weak var host: NSView?
    private var lastPoint = CGPoint(x: -1, y: -1)
    private var lastMove = 0.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        glow.type = .radial
        glow.colors = [
            CGColor(srgbRed: 1, green: 0.98, blue: 0.93, alpha: 0.16),
            CGColor(srgbRed: 1, green: 0.98, blue: 0.93, alpha: 0),
        ]
        glow.locations = [0, 1]
        glow.startPoint = CGPoint(x: 0.46, y: 0.42)
        glow.endPoint = CGPoint(x: 1.0, y: 1.0)
        glow.opacity = 0
        layer?.addSublayer(glow)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glow.frame = bounds
        CATransaction.commit()
    }
    func forget() {
        if let area { host?.removeTrackingArea(area) }
        area = nil; host = nil
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        forget()
        guard let v = window?.contentView else { return }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        v.addTrackingArea(a)
        area = a; host = v
    }
    override func mouseMoved(with e: NSEvent) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let now = CACurrentMediaTime()
        guard now - lastMove >= 0.033 else { return }  // ~30 Hz cap keeps CPU/GPU minimal
        let p = convert(e.locationInWindow, from: nil)
        let nx = max(0, min(1, p.x / bounds.width))
        let ny = max(0, min(1, p.y / bounds.height))
        guard hypot(nx - lastPoint.x, ny - lastPoint.y) >= 0.015 || glow.opacity == 0 else { return }
        lastMove = now; lastPoint = CGPoint(x: nx, y: ny)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glow.startPoint = CGPoint(x: nx, y: ny)
        glow.endPoint = CGPoint(x: nx + 0.55, y: ny + 0.55)
        glow.opacity = 1
        CATransaction.commit()
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) {
        lastPoint = CGPoint(x: -1, y: -1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glow.opacity = 0
        CATransaction.commit()
    }
}

// MARK: - The sea

extension EnvironmentValues {
    /// Forms on the window's own pages end at the sea. Sheets don't.
    var seaside: Bool { get { self[Seaside.self] } set { self[Seaside.self] = newValue } }
    private struct Seaside: EnvironmentKey { static let defaultValue = false }
    /// Current tab name so the paper stock tint shifts subtly per tab.
    var paperTab: String { get { self[PaperTab.self] } set { self[PaperTab.self] = newValue } }
    private struct PaperTab: EnvironmentKey { static let defaultValue = "passwords" }
    /// Optional 0...1 lock progress for the margin hairline and lighthouse beacon.
    var lockProgress: Double? { get { self[LockProgressKey.self] } set { self[LockProgressKey.self] = newValue } }
    private struct LockProgressKey: EnvironmentKey { static let defaultValue: Double? = nil }
    /// Hidden ⇧⌘E drafting sheet easter egg.
    var draftingMode: Bool { get { self[DraftingModeKey.self] } set { self[DraftingModeKey.self] = newValue } }
    private struct DraftingModeKey: EnvironmentKey { static let defaultValue = false }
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
    func put(_ name: String, _ s: Sprite, _ x: Double, _ y: Double, z: Double = 0, turn: Double = 0, size: Double = 1, flipX: Bool = false, opacity: Double = 1) {
        let l = used[name] ?? {
            let l = CALayer()
            l.contentsScale = 2; l.zPosition = z
            layer?.addSublayer(l); used[name] = l
            return l
        }()
        there.insert(name)
        let image = s.image.map(PaperMood.sprite)
        if l.contents as AnyObject? !== image { l.contents = image }
        l.bounds = CGRect(origin: .zero, size: s.size)
        l.anchorPoint = CGPoint(x: s.middle.x / s.size.width, y: s.middle.y / s.size.height)
        l.position = CGPoint(x: x, y: y)
        l.setAffineTransform(CGAffineTransform(rotationAngle: turn).scaledBy(x: flipX ? -size : size, y: size))
        l.opacity = Float(opacity)
    }
}

/// The clock on the wall decides where everything is, so the ship has sailed on when you come back.
struct Sea: View {
    private static let height = 150.0
    @Environment(\.lockProgress) private var lockProgress
    @Environment(\.draftingMode) private var draftingMode
    @State private var skyHover = false

    fileprivate static let stars: [(Double, Double)] = [(0.2, 0.12), (0.37, 0.3), (0.55, 0.08), (0.71, 0.24), (0.9, 0.14)]

    var body: some View {
        ZStack {
            Stage { stage, size, t in
                stage.sea(size, t, progress: lockProgress, flipShip: draftingMode, showConstellation: skyHover)
            }
            if skyHover {
                Canvas { c, s in
                    let pts = Self.stars.map { CGPoint(x: s.width * $0.0, y: s.height * $0.1) }
                    var p = Path()
                    p.move(to: pts[0]); p.addLine(to: pts[1]); p.addLine(to: pts[2]); p.addLine(to: pts[3]); p.addLine(to: pts[4])
                    p.move(to: pts[1]); p.addLine(to: pts[3])
                    c.stroke(p, with: .color(Ink.dark.opacity(0.22)), style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .frame(height: Self.height).frame(maxWidth: .infinity)
        .onContinuousHover { phase in
            let nowNight: Bool = {
                let h = Calendar.current.component(.hour, from: Date())
                return h < 6 || h >= 20
            }()
            switch phase {
            case .active(let loc):
                let overSky = nowNight && loc.y < Self.height * 0.52
                if skyHover != overSky { withAnimation(.easeOut(duration: 0.35)) { skyHover = overSky } }
            case .ended:
                if skyHover { withAnimation(.easeOut(duration: 0.45)) { skyHover = false } }
            }
        }
    }
}

private extension StageView {
    /// Synodic lunar phase 0...1 (0 = new moon, 0.5 = full moon).
    private static func moonPhase(_ date: Date) -> Double {
        let ref = Date(timeIntervalSince1970: 947182440)  // 2000-01-06 18:14 UTC (new moon)
        let days = date.timeIntervalSince(ref) / 86400.0
        let cycle = 29.530588853
        let p = days.truncatingRemainder(dividingBy: cycle) / cycle
        return p < 0 ? p + 1 : p
    }

    private static func isLanternDate(_ date: Date, phase: Double) -> Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        let decHoliday = c.month == 12 && (21...25).contains(c.day ?? 0)
        let junSolstice = c.month == 6 && (20...22).contains(c.day ?? 0)
        let fullMoon = abs(phase - 0.5) < 0.06
        return decHoliday || junSolstice || fullMoon
    }

    func sea(_ size: CGSize, _ t: Double, progress: Double?, flipShip: Bool, showConstellation: Bool) {
        let w = size.width, h = size.height, horizon = h * 0.56
        func across(_ secs: Double, _ from: Double = 0, room: Double) -> Double { (t / secs + from).truncatingRemainder(dividingBy: 1) * (w + 2 * room) - room }

        let now = Date()
        let clock = Calendar.current.dateComponents([.hour, .minute], from: now), hour = Double(clock.hour ?? 12) + Double(clock.minute ?? 0) / 60
        let day = hour >= 6 && hour < 20, along = day ? (hour - 6) / 14 : (hour + 4).truncatingRemainder(dividingBy: 24) / 10
        let phase = Self.moonPhase(now)
        let moonIndex = Int((phase * 8).rounded()) % 8
        put(day ? "sun" : "moon", day ? Drawings.sun : Drawings.moons[moonIndex], w * (0.08 + 0.84 * along), horizon - 14 - sin(along * .pi) * h * 0.27, z: 1)
        if !day {
            for (i, p) in Sea.stars.enumerated() {
                put("star\(i)", Drawings.star, w * p.0, h * p.1, z: 0, size: showConstellation ? 1.15 : (i % 2 == 0 ? 0.7 : 1), opacity: 0.55 + 0.45 * sin(t * 1.3 + Double(i) * 2))
            }
            // Rare shooting star once every 90 seconds, lasting 1.6s
            let shoot = t.truncatingRemainder(dividingBy: 90)
            if shoot < 1.6 {
                let u = shoot / 1.6
                put("shootingStar", Drawings.shootingStar, w * (0.18 + u * 0.55), h * (0.06 + u * 0.22), z: 2, opacity: sin(u * .pi) * 0.85)
            }
        }
        put("cloud0", Drawings.cloud, across(364, room: 70), h * 0.2, z: 2)
        put("cloud1", Drawings.cloud, across(560, 0.55, room: 70), h * 0.34, z: 2, size: 0.75)
        for i in 0...Int(w / Drawings.wide) { put("horizon\(i)", Drawings.horizon, Double(i) * Drawings.wide, horizon, z: 3) }
        put("hills", Drawings.hills, w * 0.7, horizon, z: 3)
        if let p = progress {
            let lx = w * 0.7 + 22, ly = horizon - 15
            put("lighthouse", Drawings.lighthouse, lx, ly, z: 4)
            let glow = 0.28 + 0.72 * max(0, min(1, p))
            put("beacon", Drawings.beacon, lx, ly - 17, z: 5, size: 0.85 + 0.3 * sin(t * 1.4), opacity: glow * (0.7 + 0.3 * sin(t * 1.4)))
        }
        put("island", Drawings.island, 30, horizon + 3, z: 4)
        if Self.isLanternDate(now, phase: phase) {
            put("lantern", Drawings.lantern, 30 + 37, horizon + 3 - 51, z: 5, size: 0.9 + 0.15 * sin(t * 1.8), opacity: 0.7 + 0.3 * sin(t * 1.8))
        }
        for (i, (x, y, k)) in [(74.0, -29.0, 1.0), (84, -24, 0.78), (2, -30, 0.85)].enumerated() {
            put("cypress\(i)", Drawings.cypress, 30 + x, horizon + 3 + y, z: 5, turn: sin(t * 0.8) * 0.03 + sin(t * 0.8 + x) * 0.015, size: k)
        }
        // Rare passing whale spout once every 180 seconds, lasting 7s
        let whale = t.truncatingRemainder(dividingBy: 180)
        if whale < 7 {
            let u = whale / 7
            let arch = sin(u * .pi)
            put("whale", Drawings.whale, w * 0.44 + u * 26, horizon + 20 - arch * 11, z: 5.5, opacity: arch * 0.9)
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
        let rawX = across(240, room: 80)
        let shipX = flipShip ? w - rawX : rawX
        let shipY = horizon + 17 + sin(t * 0.9) * 1.5
        let shipTurn = (flipShip ? -1.0 : 1.0) * sin(t * 0.9 + 0.8) * 0.035
        put("ship", Drawings.ships[stroke > 5 ? 10 - stroke : stroke], shipX, shipY, z: 7, turn: shipTurn, flipX: flipShip)
        if progress == 1 {
            put("pennant", Drawings.pennant, shipX, shipY - 54, z: 7.2, turn: shipTurn + sin(t * 3.1) * 0.08, flipX: flipShip)
        }
        for (k, secs) in [(0.0, 34.0), (0.12, 34), (0.6, 47)] {
            let beat = (t * 1.1 + k * 9).truncatingRemainder(dividingBy: 6)  // two beats, then it glides
            let wings = beat < 2 ? [2, 3, 4, 3, 2, 1, 0, 1][Int(beat * 8) % 8] : 2
            put("gull\(k)", Drawings.gulls[wings], w - across(secs, k, room: 60), h * (0.2 + k * 0.25) + sin(t * 0.4 + k * 20) * 6, z: 9, size: k == 0 ? 1 : 0.75)
        }
    }
}

/// Brief pencil-star burst shown above Epictetus when a vault unlocks.
struct Celebration: View {
    let size: CGFloat
    var body: some View {
        Stage(every: 0.08) { stage, s, t in
            for k in 0..<5 {
                let phase = (t * 1.3 + Double(k) * 0.21).truncatingRemainder(dividingBy: 1)
                let spread = (Double(k) - 2) * s.width * 0.14
                stage.put("cs\(k)", Drawings.star, s.width / 2 + spread + sin(phase * 6 + Double(k)) * 5,
                          s.height * (0.85 - phase * 0.75), size: 0.65 + phase * 0.75, opacity: sin(phase * .pi) * 0.9)
            }
        }
        .frame(width: size * 0.9, height: size * 0.45)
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

    static let moons: [Sprite] = (0..<8).map { phaseIndex in
        Sprite(CGSize(width: 40, height: 40), middle: CGPoint(x: 20, y: 20)) { g in
            let box = CGRect(x: -12, y: -12, width: 24, height: 24)
            let circle = Path(ellipseIn: box)
            // Soft outline for every phase (including new moon)
            g.fill(MarkShape(mark: .circle, seed: UInt64(phaseIndex) + 8).path(in: box.insetBy(dx: -2, dy: -2)), phaseIndex == 0 ? pale : lead)
            if phaseIndex > 0 && phaseIndex < 7 {
                // Shade the unlit portion gently with graphite strokes
                g.inside(circle) {
                    var shadow = Path()
                    let waxing = phaseIndex <= 4
                    let frac = phaseIndex == 4 ? 0.0 : (waxing ? Double(4 - phaseIndex) / 4.0 : Double(phaseIndex - 4) / 4.0)
                    if phaseIndex != 4 {
                        let rx = 12.0 * (waxing ? 1.0 : -1.0)
                        let cx = rx * (1.0 - 2.0 * frac)
                        shadow.move(to: CGPoint(x: 0, y: -13))
                        shadow.addLine(to: CGPoint(x: waxing ? -14 : 14, y: -13))
                        shadow.addLine(to: CGPoint(x: waxing ? -14 : 14, y: 13))
                        shadow.addLine(to: CGPoint(x: 0, y: 13))
                        shadow.addQuadCurve(to: CGPoint(x: 0, y: -13), control: CGPoint(x: cx, y: 0))
                        shadow.closeSubpath()
                        g.inside(shadow) {
                            g.fill(Hatch(gap: 3.0, width: 1.1, seed: 12).path(in: box.insetBy(dx: -2, dy: -2)), pale)
                        }
                    }
                }
            } else if phaseIndex == 0 {
                g.inside(circle) { g.fill(Hatch(gap: 2.8, width: 1.0, seed: 19).path(in: box.insetBy(dx: -2, dy: -2)), pale) }
            }
        }
    }

    static let shootingStar = Sprite(CGSize(width: 68, height: 28), middle: CGPoint(x: 56, y: 20)) { g in
        g.fill(lines("shoot", width: 1.3, wobble: 0.15, curved: false, [[-50, -14, 0, 0]]), lead)
        g.fill(lines("shootTail", width: 0.7, wobble: 0.2, curved: false, [[-56, -16, -24, -7]]), pale)
        g.fill(Path(ellipseIn: CGRect(x: -2, y: -2, width: 4, height: 4)), lead)
    }

    static let whale = Sprite(CGSize(width: 48, height: 34), middle: CGPoint(x: 24, y: 26)) { g in
        g.fill(lines("whaleBack", width: 1.4, wobble: 0.25, [[-18, 4, -8, -4, 4, -5, 16, 4]]), lead)
        g.fill(lines("spout", width: 0.9, wobble: 0.3, [[-2, -6, -6, -14, -10, -17], [-2, -6, 2, -15, 6, -18]]), pale)
    }

    static let lantern = Sprite(CGSize(width: 24, height: 24), middle: CGPoint(x: 12, y: 12)) { g in
        let box = CGRect(x: -9, y: -9, width: 18, height: 18)
        g.inside(Path(ellipseIn: box)) { g.fill(Hatch(gap: 2.0, width: 1.8, seed: 23).path(in: box.insetBy(dx: -1, dy: -1)), ink(0xFFD53A, 0.7)) }
        g.fill(Path(ellipseIn: CGRect(x: -2.2, y: -2.2, width: 4.4, height: 4.4)), ink(0xFFD53A, 0.95))
    }

    static let pennant = Sprite(CGSize(width: 22, height: 14), middle: CGPoint(x: 2, y: 7)) { g in
        var flag = Path()
        flag.addLines([CGPoint(x: 0, y: -4), CGPoint(x: 16, y: 0), CGPoint(x: 0, y: 4)])
        flag.closeSubpath()
        g.fill(flag, ink(0xD0574B, 0.85))
        g.fill(lines("pennantEdge", width: 0.9, wobble: 0.15, curved: false, [[0, -4, 16, 0, 0, 4]]), lead)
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

    static let lighthouse = Sprite(CGSize(width: 24, height: 34), middle: CGPoint(x: 12, y: 32)) { g in
        var body = Path()
        body.addLines([CGPoint(x: -5, y: 0), CGPoint(x: -3, y: -18), CGPoint(x: 3, y: -18), CGPoint(x: 5, y: 0)])
        body.closeSubpath()
        g.fill(body, paper)
        g.fill(lines("lighthouse", width: 1.1, wobble: 0.2, curved: false, [[-5, 0, -3, -18, 3, -18, 5, 0], [-4.2, -7, 4.2, -7], [-3.6, -13, 3.6, -13], [-4.2, -18, 0, -23, 4.2, -18]]), lead)
    }

    static let beacon = Sprite(CGSize(width: 36, height: 36), middle: CGPoint(x: 18, y: 18)) { g in
        let box = CGRect(x: -14, y: -14, width: 28, height: 28)
        g.inside(Path(ellipseIn: box)) { g.fill(Hatch(gap: 2.2, width: 2, seed: 13).path(in: box.insetBy(dx: -2, dy: -2)), ink(0xFFD53A, 0.55)) }
        g.fill(Path(ellipseIn: CGRect(x: -3, y: -3, width: 6, height: 6)), ink(0xFFD53A, 0.95))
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
