// Askesis: Epictetus, who taught askesis. In the app he's a flipbook that follows your cursor: his eyes get there first and
// his head comes after. Left alone he blinks and looks around, and he smiles when something went well. Don't touch his nose.

import SwiftUI

// MARK: - The flipbook

/// Every way he can hold his head, as make_icon.swift drew and measured them. Across is 0...1, down is in the same measure.
private struct Heads: Decodable {
    struct Eye: Decodable {
        let at, x, y: [CGFloat]  // the iris when he looks straight ahead, and one iris sideways and down from there
        let room: CGFloat        // half the width of the eye, in irises
        let open, half: [CGFloat]
    }
    struct Head: Decodable { let patch, nose: [CGFloat], eyes: [Eye] }
    let turns, pitches, size: [CGFloat]
    let heads: [String: Head]

    static let all: Heads? = Bundle.main.url(forResource: "Heads", withExtension: "json", subdirectory: "Faces")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Heads.self, from: $0) }
}

@MainActor final class Epictetus: ObservableObject {
    static let shared = Epictetus()
    @Published fileprivate(set) var smiles = 0
    @Published fileprivate(set) var celebrations = 0
    fileprivate var smiledAt = Date.distantPast
    fileprivate var celebratedAt = Date.distantPast
    static func smile() { shared.smiledAt = Date(); shared.smiles += 1 }
    static func celebrate() {
        let now = Date()
        shared.smiledAt = now; shared.smiles += 1
        shared.celebratedAt = now; shared.celebrations += 1
    }

    private static var pages: [String: (image: CGImage, used: Int)] = [:]
    private static var turned = 0

    /// One drawing at the size it's shown (he's `height` tall), so nothing has to be resized when he moves. Eyes that are
    /// half or fully closed are laid over the same head.
    fileprivate struct Page: Sendable {
        let name: String
        var lids = 2
        let height: CGFloat
        var key: String { "\(name) \(lids) \(Int(height)) \(PaperMood.hour)" }
    }

    /// The drawing, if it has been unpacked.
    fileprivate static func ready(_ p: Page) -> CGImage? {
        guard let i = pages[p.key]?.image else { return nil }
        turned += 1
        pages[p.key]!.used = turned
        return i
    }

    /// Unpacks it right here. That takes long enough to hold up the window, so only when there's nothing else to show.
    fileprivate static func now(_ p: Page) -> CGImage? { ready(p) ?? keep(draw(p), p.key) }

    /// Unpacks it next to everything else. False if there's no such drawing.
    fileprivate static func prepare(_ p: Page) async -> Bool {
        let key = p.key
        return keep(await Task.detached(priority: .userInitiated) { draw(p) }.value, key) != nil
    }

    private static func keep(_ i: CGImage?, _ key: String) -> CGImage? {
        guard let i else { return nil }
        if pages[key] == nil, pages.count >= 16, let old = pages.min(by: { $0.value.used < $1.value.used }) { pages[old.key] = nil }
        turned += 1
        pages[key] = (i, turned)
        return i
    }

    nonisolated private static func draw(_ p: Page) -> CGImage? {
        var over: (CGImage, CGRect)?
        if p.lids < 2, let q = Heads.all?.heads[String(p.name.dropFirst(5))]?.patch, let i = picture(p.name + (p.lids == 1 ? "-half" : "-shut")) {
            over = (i, CGRect(x: q[0], y: q[1], width: q[2], height: q[3]))
        }
        return picture(p.name).flatMap { unpacked($0, over, p.height) }.map(PaperMood.tinted)
    }

    nonisolated private static func picture(_ name: String) -> CGImage? {
        Bundle.main.url(forResource: name, withExtension: "heic", subdirectory: "Faces")
            .flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Unpacked once, into plain pixels. Left to itself macOS may unpack the file again every time he blinks.
    nonisolated private static func unpacked(_ whole: CGImage, _ over: (CGImage, CGRect)?, _ height: CGFloat) -> CGImage? {
        func plain(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            c.interpolationQuality = .high
            draw(c)
            return c.makeImage()
        }
        var i = whole
        if let (patch, r) = over, let both = plain(whole.width, whole.height, { c in
            c.draw(whole, in: CGRect(x: 0, y: 0, width: whole.width, height: whole.height))
            let up = CGRect(x: r.minX, y: CGFloat(whole.height) - r.maxY, width: r.width, height: r.height)
            c.clear(up)
            c.draw(patch, in: up)
        }) { i = both }
        let k = min(1, height * 2 / 513)  // two pixels to a point; he's 513 pixels tall in the files, and what he holds matches
        let w = Int((CGFloat(i.width) * k).rounded()), h = Int((CGFloat(i.height) * k).rounded())
        return plain(w, h) { $0.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h)) }
    }
}

// MARK: - Where he looks

/// His neck and his eyes. It only runs while something moves.
@MainActor private final class Gaze: ObservableObject {
    struct Look: Equatable {
        var turn = 0, pitch = 0  // which drawing
        var eyes = CGPoint.zero  // -1...1, from straight ahead
        var lids = 2             // 0 closed, 2 open
    }
    private(set) var look = Look() { didSet { if look != oldValue { changed() } } }
    var changed: () -> Void = {}
    @Published private(set) var peeking = false  // asleep, with one look at who's there
    @Published fileprivate(set) var hovering = false

    static let rest = CGPoint.zero, atYou = CGPoint(x: -0.42, y: 0)  // turns of his head: he sits half turned to the right
    private var head = rest, speed = CGPoint.zero, eyes = CGPoint.zero
    private var glance = rest            // where he looks when nothing asks for it
    private var cursor: CGPoint?         // from the middle of his face, in points
    private var over = false             // the cursor is on him
    private var moved = Date.distantPast, blinked = Date.distantPast
    private var going: Task<Void, Never>?, watching: Task<Void, Never>?
    var asleep = false { didSet { if asleep != oldValue { if peeking { peeking = false }; look.lids = asleep ? 0 : 2 } } }
    /// While he smiles or sneezes, nothing else gets his attention.
    var busy = false { didSet { if !busy { wake() } } }
    var attentive: Bool { cursor != nil }

    init() { place() }

    func stop() {
        going?.cancel(); watching?.cancel()
        going = nil; watching = nil; cursor = nil; over = false
    }

    func notice(_ at: CGPoint, over: Bool) {
        cursor = at; moved = Date(); self.over = over
        if hovering != over { hovering = over }
        if asleep { peek(over) }
        wake()
        guard watching == nil else { return }
        watching = Task { [weak self] in  // a cursor that lies still gets boring
            while let self, !Task.isCancelled {
                let left = 3.5 - Date().timeIntervalSince(self.moved)
                if left <= 0 && !self.over { break }
                try? await Task.sleep(for: .seconds(max(0.5, left)))
            }
            guard let self, !Task.isCancelled else { return }
            self.watching = nil; self.cursor = nil
            self.wake()
        }
    }

    func left() { over = false; if hovering { hovering = false }; if asleep { peek(false) } }

    private func peek(_ on: Bool) {
        look.lids = on ? 1 : 0
        if peeking != on { peeking = on }
    }

    func glance(_ to: CGPoint) { glance = to; wake() }

    /// Turns there and waits until he's there.
    func face(_ to: CGPoint) async {
        glance(to)
        for _ in 0..<60 where going != nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func blink() async {
        blinked = Date()
        for l in [1, 0, 1, 2] {
            if asleep { return }
            look.lids = l
            try? await Task.sleep(for: .milliseconds(l == 0 ? 70 : 40))
        }
    }

    private func wake() {
        guard going == nil else { return }
        going = Task { [weak self] in
            var last = CACurrentMediaTime()
            while let self, !Task.isCancelled {
                let now = CACurrentMediaTime()
                if self.step(min(now - last, 0.04)) { break }
                last = now
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.going = nil }
        }
    }

    /// Where his head goes, and the point he looks at, as a turn of the head.
    private var aim: (head: CGPoint, at: CGPoint) {
        guard !busy, let c = cursor else { return (glance, glance) }
        let x = atan(c.x / 230), y = atan(c.y / 330)
        if asleep { return (Self.rest, CGPoint(x: x * 0.4 - 0.2, y: y * 0.3)) }
        return (CGPoint(x: min(0.2, max(-0.5, Self.atYou.x + x * 0.5)), y: min(0.14, max(-0.14, y * 0.2))),
                CGPoint(x: Self.atYou.x + x * 0.64, y: y * 0.36))
    }

    /// One moment further. True when there's nothing left to do.
    private func step(_ dt: Double) -> Bool {
        let (to, at) = aim
        // His head is heavy: it starts slowly, stops softly and never swings past.
        let pull = 8.0
        speed.x += (pull * pull * (to.x - head.x) - 2 * pull * speed.x) * dt
        speed.y += (pull * pull * (to.y - head.y) - 2 * pull * speed.y) * dt
        head.x += speed.x * dt; head.y += speed.y * dt
        // His eyes are quick, and settle back as his head catches up.
        func part(_ v: CGFloat) -> CGFloat { min(1, max(-1, v)) }
        let want = CGPoint(x: part((at.x - head.x) / 0.26), y: part((at.y - head.y) / 0.2)), k = 1 - exp(-dt / 0.045)
        let jump = abs(want.x - eyes.x)
        eyes.x += (want.x - eyes.x) * k; eyes.y += (want.y - eyes.y) * k
        // People blink when they look somewhere else entirely.
        if jump > 0.9, !asleep, !busy, look.lids == 2, Date().timeIntervalSince(blinked) > 2.5 { Task { await blink() } }

        let done = hypot(to.x - head.x, to.y - head.y) < 0.003 && hypot(speed.x, speed.y) < 0.02 && hypot(want.x - eyes.x, want.y - eyes.y) < 0.02
        if done { head = to; speed = .zero; eyes = want }
        place()
        return done
    }

    private func place() {
        guard let h = Heads.all else { return }
        /// The nearest drawing, but not back and forth between two of them.
        func nearest(_ all: [CGFloat], _ v: CGFloat, _ now: Int) -> Int {
            let best = all.indices.min { abs(all[$0] - v) < abs(all[$1] - v) } ?? 0
            return abs(all[now] - v) < abs(all[1] - all[0]) * 0.62 ? now : best
        }
        var l = look
        l.turn = nearest(h.turns, head.x, look.turn); l.pitch = nearest(h.pitches, head.y, look.pitch)
        l.eyes = CGPoint(x: (eyes.x * 30).rounded() / 30, y: (eyes.y * 30).rounded() / 30)
        look = l
    }
}

/// How he is drawn right now, apart from where he looks.
private struct Pose: Equatable {
    var size: CGFloat, asleep: Bool, still: Bool
    var smile = 0   // 0...2
    var wink = 2    // his eyes while he smiles
    var sneeze = 0  // 0...6
    var item: String?
}

/// He's a few layers, so that following the cursor doesn't redraw the page he's on.
private struct Figure: NSViewRepresentable {
    let gaze: Gaze, pose: Pose, touched: () -> Void

    func makeNSView(context: Context) -> FigureView { FigureView(gaze) }
    func updateNSView(_ v: FigureView, context: Context) { gaze.asleep = pose.asleep; v.touched = touched; v.pose = pose }
    static func dismantleNSView(_ v: FigureView, coordinator: ()) { v.forget() }
}

private final class FigureView: NSView {
    var pose = Pose(size: 0, asleep: false, still: false) { didSet { if pose != oldValue { show() } } }
    var touched: () -> Void = {}
    private let gaze: Gaze
    private let face = CALayer(), item = CALayer(), irises = [CAShapeLayer(), CAShapeLayer()], openings = [CAShapeLayer(), CAShapeLayer()]
    private var held: CGImage?  // the picture of what he's holding
    private var area: NSTrackingArea?, page: NSView?

    init(_ gaze: Gaze) {
        self.gaze = gaze
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(face)
        for (iris, opening) in zip(irises, openings) {
            iris.fillColor = CGColor(srgbRed: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255, alpha: 0.9)
            iris.mask = opening  // the iris only shows between the lids
            layer?.addSublayer(iris)
        }
        layer?.addSublayer(item)
        gaze.changed = { [weak self] in self?.show() }
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); show() }

    private var drawn = Gaze.Look()  // the head that's on the page, which can be a moment behind where he wants to look
    private var plain = true         // not smiling or sneezing
    private var unpacking = false
    private var head: Heads.Head? { Heads.all?.heads["\(drawn.turn)-\(drawn.pitch)"] }

    /// He holds still until the next drawing is ready, one at a time: by then he may want another one.
    private func unpack(_ p: Epictetus.Page) {
        guard !unpacking else { return }
        unpacking = true
        Task { [weak self] in
            let done = await Epictetus.prepare(p)
            self?.unpacking = false
            if done { self?.show() }
        }
    }

    private func show() {
        guard bounds.width > 0, pose.size > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let w = bounds.width
        var look = gaze.look
        if pose.still { look.lids = pose.asleep ? 0 : 2 }
        let next = pose.sneeze > 0 ? Epictetus.Page(name: "Face-sneeze\(pose.sneeze)", height: pose.size)
            : pose.smile > 0 ? Epictetus.Page(name: "Face-smile\(pose.smile)-eyes\(pose.wink)", height: pose.size)
            : Epictetus.Page(name: "Head-\(look.turn)-\(look.pitch)", lids: look.lids, height: pose.size)
        face.frame = bounds
        if let i = face.contents == nil ? Epictetus.now(next) : Epictetus.ready(next) {
            face.contents = i
            drawn = look; plain = pose.sneeze == 0 && pose.smile == 0
        } else {
            unpack(next)
        }
        let lids = drawn.lids
        for (k, iris) in irises.enumerated() {
            guard plain, lids > 0, let e = head?.eyes[k] else { iris.isHidden = true; continue }
            iris.isHidden = false
            let lid = lids == 1 ? e.half : e.open, opening = CGMutablePath(), round = CGMutablePath()
            opening.addLines(between: stride(from: 0, to: lid.count - 1, by: 2).map { CGPoint(x: lid[$0] * w, y: lid[$0 + 1] * w) })
            opening.closeSubpath()
            openings[k].path = opening
            // Straight ahead is a little right of the middle, so there's more room on the left.
            let at = gaze.look.eyes, x = at.x * e.room * (at.x > 0 ? 0.36 : 0.6), y = at.y * 0.55
            round.addLines(between: (0..<20).map { k in
                let a = Double(k) / 20 * 2 * .pi, r = 1.09 + 0.04 * sin(a * 3 + 1), u = x + cos(a) * r, v = y + sin(a) * r
                return CGPoint(x: (e.at[0] + e.x[0] * u + e.y[0] * v) * w, y: (e.at[1] + e.x[1] * u + e.y[1] * v) * w)
            })
            round.closeSubpath()
            iris.path = round
        }
        if let p = pose.item.map({ Epictetus.Page(name: $0, height: pose.size) }) {
            if let i = held == nil ? Epictetus.now(p) : Epictetus.ready(p) { held = i } else { unpack(p) }
        } else { held = nil }
        item.contents = held
        if let held { item.frame = CGRect(x: 0, y: 0, width: w, height: w * CGFloat(held.height) / CGFloat(held.width)) }  // the laptop and the tablet hang a little below him
    }

    // Only his nose takes clicks. Anywhere else on him still drags the window.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !pose.asleep, let n = head?.nose, let from = superview else { return nil }
        let p = convert(point, from: from), r = pose.size * 0.1
        return hypot(p.x - n[0] * bounds.width, p.y - n[1] * bounds.width) < r ? self : nil
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with e: NSEvent) { touched() }

    // The cursor anywhere in the window, not only over him.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        forget()
        guard let v = window?.contentView else { return }
        let a = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        v.addTrackingArea(a)
        area = a; page = v
    }

    func forget() {
        if let area { page?.removeTrackingArea(area) }
        area = nil; page = nil
    }

    override func mouseMoved(with e: NSEvent) {
        guard !pose.still else { return }
        let p = convert(e.locationInWindow, from: nil)
        gaze.notice(CGPoint(x: p.x - bounds.width * 0.62, y: p.y - bounds.height * 0.47), over: bounds.contains(p))
    }
    override func mouseEntered(with e: NSEvent) { mouseMoved(with: e) }
    override func mouseExited(with e: NSEvent) { gaze.left() }
}

// MARK: - The man himself

struct Portrait: View {
    enum Item: String { case phone = "Phone", tablet = "Tablet", laptop = "Laptop" }
    var size: CGFloat  // his height, hat included
    var asleep = false
    var holding: Item?
    @ObservedObject private var him = Epictetus.shared
    @StateObject private var gaze = Gaze()
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var smile = 0
    @State private var wink = 2
    @State private var sneeze = 0
    @State private var sneezes = 0
    @State private var tap = false  // which of his fingers are down
    @State private var boops: [Date] = []
    @State private var quip: String?
    @State private var celebrating = false

    private static let boopQuips = ["Focus.", "Not now.", "Enough.", "Back to work."]
    private static let nightQuips = ["Go to sleep.", "Nothing good is scrolled after midnight.", "Tomorrow still exists."]

    var body: some View {
        Group {
            if Heads.all != nil {
                Figure(gaze: gaze, pose: Pose(size: size, asleep: asleep, still: still, smile: smile, wink: wink, sneeze: sneeze,
                                              item: holding.map { $0.rawValue + ($0 == .laptop && tap ? "-typing" : "") }), touched: achoo)
            } else {
                MarkView(mark: .person, size: size * 0.6)
            }
        }
        .frame(width: size * 704 / 876, height: size)
        .overlay(alignment: .topTrailing) { if asleep && !still && !gaze.peeking { Snores(size: size * 0.1).offset(x: size * 0.1, y: size * 0.12) } }
        .overlay(alignment: .top) {
            if celebrating && !still {
                Celebration(size: size).offset(y: -size * 0.08)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let quip {
                Text(quip)
                    .font(.hand(max(13, size * 0.08)))
                    .foregroundStyle(Ink.dark.opacity(0.86))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Ink.paper.opacity(0.95))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.dark.opacity(0.35), lineWidth: 1))
                    }
                    .fixedSize()
                    .offset(x: size * 0.28, y: -size * 0.06)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    .allowsHitTesting(false)
            }
        }
        .task(id: [him.smiles, asleep ? 1 : 0, sneezes]) { await live() }
        .task(id: him.celebrations) {
            guard him.celebrations > 0, Date().timeIntervalSince(him.celebratedAt) < 2 else { return }
            withAnimation(.easeOut(duration: 0.2)) { celebrating = true }
            await wait(2.6)
            withAnimation(.easeOut(duration: 0.4)) { celebrating = false }
        }
        .task(id: gaze.hovering) {
            guard gaze.hovering, !asleep, quip == nil else { return }
            let hour = Calendar.current.component(.hour, from: Date())
            guard hour < 5 else { return }
            await wait(2.0)
            guard !Task.isCancelled, gaze.hovering, !asleep, quip == nil else { return }
            withAnimation(.easeOut(duration: 0.35)) { quip = Self.nightQuips.randomElement() }
            await wait(3.6)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.45)) { quip = nil } }
        }
        .task { if holding == .laptop && !still { await type() } }
        .onDisappear { gaze.stop() }
        .accessibilityHidden(true)
    }

    private func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    private func achoo() {
        guard !asleep, sneeze == 0 else { return }
        let now = Date()
        boops = boops.filter { now.timeIntervalSince($0) < 8 } + [now]
        if boops.count >= 3 {
            boops = []
            Task {
                gaze.busy = true
                await gaze.face(CGPoint(x: 0.85, y: -0.05))  // turns away in quiet judgment
                withAnimation(.easeOut(duration: 0.2)) { quip = Self.boopQuips.randomElement() }
                await wait(2.6)
                withAnimation(.easeOut(duration: 0.35)) { quip = nil }
                gaze.busy = false
                gaze.glance(Gaze.rest)
            }
            return
        }
        Task {
            gaze.busy = true
            await gaze.face(Gaze.atYou)
            for (page, time) in [(1, 0.16), (2, 0.14), (3, 0.42), (4, 0.2), (5, 0.1), (6, 0.5)] { sneeze = page; await wait(time) }
            smile = 0; sneeze = 0
            gaze.busy = false
            sneezes += 1  // back to normal
        }
    }

    /// He writes a few words, thinks, and writes on.
    private func type() async {
        while !Task.isCancelled {
            await wait(.random(in: 1.2...4))
            for _ in 0..<Int.random(in: 8...26) where !Task.isCancelled && sneeze == 0 && (NSApp.isActive || isDemo) {
                tap.toggle()
                await wait(.random(in: 0.08...0.19))
            }
        }
    }

    private func live() async {
        if asleep { return }
        if smile > 0 { smile = 0 }
        if sneeze == 0 { gaze.busy = false }
        if Date().timeIntervalSince(him.smiledAt) < 1 { await beam() }
        if still { return }
        gaze.glance(Gaze.rest)
        while !Task.isCancelled {
            await wait(.random(in: 2.4...6))
            if Task.isCancelled { return }
            if !NSApp.isActive && !isDemo { continue }  // nobody is looking
            await gaze.blink()
            if !gaze.attentive && Int.random(in: 0..<3) == 0 {
                // at you, up at the sky, at what he's holding, or away
                gaze.glance([Gaze.atYou, Gaze.atYou, CGPoint(x: -0.2, y: -0.12), CGPoint(x: 0.1, y: holding == nil ? 0.05 : 0.12), CGPoint(x: 0.18, y: -0.04)].randomElement()!)
                await wait(.random(in: 1.2...2.6))
                gaze.glance(Gaze.rest)
            }
        }
    }

    private func beam() async {
        gaze.busy = true
        if !still { await gaze.face(Gaze.rest) }
        wink = 2
        for s in [1, 2] { if Task.isCancelled { return }; smile = s; await wait(0.08) }
        await wait(0.9)
        if !still { for e in [1, 0, 1, 2] { if Task.isCancelled { return }; wink = e; await wait(e == 0 ? 0.07 : 0.045) } }
        await wait(1.1)
        for s in [1, 0] { if Task.isCancelled { return }; smile = s; await wait(0.08) }
        gaze.busy = false
    }
}
