// Askesis: the lock in front of everything. It snaps shut when you lock something, and springs open when a lock has run
// out. Everything behind it goes grey.

import SwiftUI

// MARK: - What it shows

struct LockScene: Equatable {
    enum Kind { case locking, locked, unlocked }
    var id = UUID()
    var kind: Kind
    var title: String
    var text = ""
    var inSheet = false  // over the sheet that's open, not the window
}

/// The locks you're waiting for, kept between launches: the first time Askesis sees one open, it can show it.
@MainActor
final class Waitlist {
    struct Entry: Codable { var name: String; var since: Double; var opened = false }
    private static let key = "waitingLocks"
    private(set) var entries: [String: Entry]
    var anyOpened: Bool { entries.values.contains { $0.opened } }

    init() { entries = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:] }

    func waits(for scope: String) -> Bool { entries.contains { $0.key.hasPrefix(scope) && !$0.value.opened } }

    /// What's locked now in one part of the app. One that was locked and isn't any more is over, or (`over` is nil) not known yet, or forgotten.
    func update(_ scope: String, locked: [String: Entry], over: (String) -> Bool?) {
        var new = entries
        for (k, e) in locked { new[scope + k] = e }
        for (k, e) in entries where k.hasPrefix(scope) && !e.opened && locked[String(k.dropFirst(scope.count))] == nil {
            guard let done = over(String(k.dropFirst(scope.count))) else { continue }
            if done { new[k]?.opened = true } else { new[k] = nil }
        }
        save(new)
    }

    func opened(_ key: String) {
        guard entries[key] != nil else { return }
        var new = entries
        new[key]?.opened = true
        save(new)
    }

    func takeOpened() -> [Entry] {
        let done = entries.filter { $0.value.opened }
        save(entries.filter { !$0.value.opened })
        return done.values.sorted { $0.name < $1.name }
    }

    private func save(_ new: [String: Entry]) {
        guard new.count != entries.count || new.contains(where: { k, e in entries[k].map { $0.name != e.name || $0.since != e.since || $0.opened != e.opened } ?? true }) else { return }
        entries = new
        UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: Self.key)
    }
}

extension AppModel {
    /// Does something that locks, behind a lock that stays open until it's done and then snaps shut.
    func locking(_ name: String, _ text: String, _ work: @escaping () async throws -> Void) {
        let scene = LockScene(kind: .locking, title: "Locking \(name)…"), began = Date()
        lockScene = scene
        run {
            do { try await work() } catch {
                if self.lockScene?.id == scene.id { self.lockScene = nil }
                throw error
            }
            Task {
                try? await Task.sleep(for: .seconds(max(0, 0.8 + began.timeIntervalSinceNow)))  // long enough to see it's open
                guard self.lockScene?.id == scene.id else { return }
                self.finish(LockScene(id: scene.id, kind: .locked, title: "\(name) Is Locked", text: text), after: 2.6)
            }
        }
    }

    /// Already locked: only the snap.
    func locked(_ name: String, _ text: String) {
        finish(LockScene(kind: .locked, title: "\(name) Is Locked", text: text), after: 3)
    }

    private func finish(_ scene: LockScene, after seconds: Double) {
        lockScene = scene
        Epictetus.smile()
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if lockScene == scene { lockScene = nil }
        }
    }

    /// A lock ran out: show it opening, once, when you're there to see it.
    func celebrate() {
        guard waitlist.anyOpened, unlocked, status != nil, lockScene == nil, !anySheetOpen, !showingError, NSApp.isActive || isDemo else { return }
        let done = waitlist.takeOpened()
        let names = done.count > 3 ? "\(done.count) Locks" : Words.list(done.map(\.name))
        let time = done.map { Date().timeIntervalSince1970 - $0.since }.max() ?? 0
        finish(LockScene(kind: .unlocked, title: "\(names) \(done.count == 1 ? "Is" : "Are") Unlocked", text: "Locked for \(Words.length(time))."), after: 6)
    }

    /// Vaults: over once it really opened (see autoOpen), not just when the clock says so.
    func watchVaults(_ s: AppStatus) {
        var locked: [String: Waitlist.Entry] = [:]
        var all = s.others
        all["social"] = s.main
        for (name, v) in all where v.exists && !v.isOpen(at: Date()) {
            let own = name.hasPrefix("own-") ? String(name.dropFirst(4)) : nil
            let names = own.map { [s.main.platform($0).label] }
                ?? v.accounts.filter { $0.value.passwords > 0 && $0.value.vault == nil }.keys.sorted().map { v.platform($0).label }
            guard !names.isEmpty, own == nil || (s.main.accounts[own!]?.passwords ?? 0) > 0 else { continue }
            locked[name] = .init(name: names.count > 3 ? "\(names.count) Passwords" : Words.list(names), since: v.createdTs ?? Date().timeIntervalSince1970)
        }
        waitlist.update("vault:", locked: locked) { all[$0]?.exists == true ? nil : false }
    }

    func watchMac(_ s: MacStatus) {
        guard s.service else { return }  // it can't tell
        var locked: [String: Waitlist.Entry] = [:]
        for p in s.profiles where p.until != nil { locked[p.id] = .init(name: p.name, since: p.since ?? Date().timeIntervalSince1970) }
        waitlist.update("mac:", locked: locked) { id in s.profiles.contains { $0.id == id } }
        celebrate()
    }

    func watchPhone(_ d: Handheld, _ s: PhoneStatus) {
        var locked: [String: Waitlist.Entry] = [:]
        for l in s.locks where l.state == "on" { locked[l.id] = .init(name: d.name, since: l.since ?? Date().timeIntervalSince1970) }
        waitlist.update(d.rawValue + ":", locked: locked) { id in s.locks.contains { $0.id == id && $0.state == "ended" } }
        celebrate()
    }

    /// Looks whether a Mac, iPhone or iPad lock you're waiting for has ended, whatever tab you're on.
    func checkWaiting() async {
        if waitlist.waits(for: "mac:") { await refreshMac() }
        for d in [Handheld.iphone, .ipad] where waitlist.waits(for: d.rawValue + ":") { await refreshPhone(d) }
    }

    /// The folder with the puzzle of every lock so far, in the Finder.
    func openArchive() {
        run {
            struct Reply: Decodable { let path: String }
            let r = try await self.call("archive", as: Reply.self)
            if !isDemo { NSWorkspace.shared.open(URL(fileURLWithPath: r.path, isDirectory: true)) }
        }
    }
}

// MARK: - Over the window, or over a sheet

struct LockCurtain: ViewModifier {
    @EnvironmentObject var model: AppModel
    let sheet: Bool
    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if let s = model.lockScene, s.inSheet == sheet {
                    LockStage(scene: s) { if s.kind != .locking { model.lockScene = nil } }
                        .id(s.id).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.28), value: model.lockScene?.id)
            .ignoresSafeArea()
        }
    }
}

extension View {
    func lockCurtain(sheet: Bool = false) -> some View { modifier(LockCurtain(sheet: sheet)) }
}

struct LockStage: View {
    let scene: LockScene
    let dismiss: () -> Void
    private let paper = PaperMood.now
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var there = false
    @State private var open: Double
    @State private var turn = 0.0
    @State private var tilt = 0.0
    @State private var drop = 0.0
    @State private var time = 1.0    // the ring around it: what's left of the time
    @State private var spark = 1.0   // 0: just struck, 1: gone
    @State private var told: Bool
    @State private var drawing: UInt64 = 0

    init(scene: LockScene, dismiss: @escaping () -> Void) {
        self.scene = scene
        self.dismiss = dismiss
        _open = State(initialValue: scene.kind == .unlocked ? 0 : 1)
        _told = State(initialValue: scene.kind == .locking)
    }

    var body: some View {
        ZStack {
            Color(hex: 0xBDBDC2).opacity(0.8)
            RadialGradient(colors: [paper, paper.opacity(0.94), paper.opacity(0)], center: .center, startRadius: 60, endRadius: 330)
            VStack(spacing: 20) {
                ZStack {
                    if scene.kind == .unlocked {
                        PencilRing(seed: 5).fill(Ink.lead).mask { Circle().trim(from: 0, to: time).stroke(style: .init(lineWidth: 40)).rotationEffect(.degrees(-90)) }
                            .frame(width: 292, height: 292)
                    }
                    Sparks().fill(scene.kind == .unlocked ? Ink.crayon(Ink.green) : Ink.lead)
                        .frame(width: 290, height: 290).scaleEffect(0.82 + 0.24 * spark).opacity(spark < 1 ? 1 - spark * spark : 0)
                    Padlock(open: open, turn: turn, seed: 1 + drawing * 17)
                        .rotationEffect(.degrees(tilt), anchor: .bottom).offset(y: drop)
                }
                .frame(height: 300)
                VStack(spacing: 6) {
                    Text(scene.title).font(.hand(32)).multilineTextAlignment(.center)
                    Text(scene.text.isEmpty ? " " : scene.text).font(.text(15.5)).multilineTextAlignment(.center)
                }
                .foregroundStyle(Ink.dark).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
                .modifier(Wipe(part: told || still ? 1 : 0))
                .overlay(alignment: .top) {
                    if scene.kind == .unlocked, !told, !still { Text("Time's Up").font(.hand(32)).foregroundStyle(Ink.soft).fixedSize().transition(.opacity) }
                }
            }
            .scaleEffect(there || still ? 1 : 0.86)
            .padding(.bottom, 20)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .onExitCommand(perform: dismiss)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(scene.title) \(scene.text)").accessibilityAddTraits(.isModal)
        .onAppear { withAnimation(.timingCurve(0.2, 0.9, 0.2, 1, duration: 0.35)) { there = true } }
        .task(id: scene.kind) { await play() }
    }

    private func play() async {
        func wait(_ s: Double) async -> Bool { (try? await Task.sleep(for: .seconds(s))) != nil }
        AccessibilityNotification.Announcement(scene.title).post()
        if still {
            (open, time, told) = (scene.kind == .locked ? 0 : 1, 0, true)
            return
        }
        switch scene.kind {
        case .locking:  // gone over with the pencil until it's done
            while await wait(0.15) { drawing = (drawing + 1) % 3 }
        case .locked:
            if !there || !told { guard await wait(0.4) else { return } }
            withAnimation(.easeIn(duration: 0.15)) { open = 0 }
            guard await wait(0.15) else { return }
            strike()
            withAnimation(.easeOut(duration: 0.06)) { drop = 9 }
            guard await wait(0.06) else { return }
            withAnimation(.easeOut(duration: 0.22)) { drop = 0 }
            withAnimation(.easeOut(duration: 0.4)) { told = true }
        case .unlocked:
            guard await wait(0.45) else { return }
            withAnimation(.easeInOut(duration: 0.95)) { time = 0 }  // the last of the time runs out
            guard await wait(1.05) else { return }
            withAnimation(.easeInOut(duration: 0.24)) { turn = 90 }
            guard await wait(0.26) else { return }
            for a in [-3.5, 3, -2, 0] {
                withAnimation(.easeInOut(duration: 0.07)) { tilt = a }
                guard await wait(0.07) else { return }
            }
            strike()
            withAnimation(.timingCurve(0.1, 0.9, 0.2, 1, duration: 0.32)) { open = 1 }
            withAnimation(.easeOut(duration: 0.45).delay(0.12)) { told = true }
        }
    }

    private func strike() {
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        spark = 0
        withAnimation(.easeOut(duration: 0.55)) { spark = 1 }
    }
}

// MARK: - The drawing

/// A brass padlock. `open` 0 is shut, 1 is up and swung aside.
struct Padlock: View {
    let open: Double
    let turn: Double
    let seed: UInt64
    private static let brass: UInt32 = 0xD69A1E

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                Shackle(part: .metal, seed: seed).fill(PaperMood.now)
                Hatch(gap: 4.2, width: 1.6, seed: 21).fill(Ink.paleLead).mask { Shackle(part: .metal, seed: seed).fill(.black) }
                Shackle(part: .lines, seed: seed).fill(Ink.lead)
            }
            .frame(width: 156, height: 170)
            .rotationEffect(.degrees(13 * open), anchor: UnitPoint(x: 119.0 / 156, y: 96.0 / 170))
            .offset(y: -30 * open)
            ZStack {
                RoundedRectangle(cornerRadius: 20).inset(by: 2).fill(PaperMood.now)
                ZStack {
                    Hatch(gap: 3, width: 2.7, seed: 4).fill(Ink.crayon(Self.brass)).opacity(0.85)
                    Hatch(gap: 4.6, width: 1.7, seed: 8).fill(Ink.paleLead).frame(width: 46).frame(maxWidth: .infinity, alignment: .trailing)
                    Hatch(gap: 5, width: 1.5, seed: 9).fill(Ink.paleLead).mask { LinearGradient(colors: [.clear, .black], startPoint: .init(x: 0.5, y: 0.55), endPoint: .bottom) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 20).inset(by: 3))
                Frame(radius: 20, width: 3.4, seed: seed).fill(Ink.lead)
                Keyhole(seed: seed).fill(Ink.dark).frame(width: 26, height: 44).rotationEffect(.degrees(turn), anchor: UnitPoint(x: 0.5, y: 0.3))
            }
            .frame(width: 156, height: 124)
            .offset(y: 94)
        }
        .frame(width: 156, height: 218, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// The steel bow. Its right leg is longer: it stays in the lock when it's open.
private struct Shackle: Shape {
    enum Part: String { case metal, lines }
    let part: Part
    let seed: UInt64
    func path(in r: CGRect) -> Path {
        Sketchbook.page("shackle " + part.rawValue, r, [], seed) {
            let left = r.minX + 37, right = r.minX + 119, top = r.minY + 53, thick = 21.0
            func bow(_ d: Double) -> [CGPoint] {  // d: how far outside the middle of the steel
                let mid = (left + right) / 2, radius = (right - left) / 2 + d
                let up = Stroke.line(CGPoint(x: left - d, y: r.minY + 118), CGPoint(x: left - d, y: top))
                let over: [CGPoint] = (1..<20).map { k in
                    let w = Double.pi * (1 + Double(k) / 20)
                    return CGPoint(x: mid + cos(w) * radius, y: top + sin(w) * radius)
                }
                return up + over + Stroke.line(CGPoint(x: right + d, y: top), CGPoint(x: right + d, y: r.maxY - 8))
            }
            if part == .metal {
                var p = Path()
                p.addLines(bow(thick / 2) + bow(-thick / 2).reversed())
                p.closeSubpath()
                return p
            }
            var p = Path()
            for (i, d) in [thick / 2, -thick / 2].enumerated() {
                p.addPath(Stroke.ribbon(bow(d), width: 3.2, seed: seed &+ UInt64(i) * 7, wobble: 0.9))
                p.addPath(Stroke.ribbon(bow(d), width: 1.4, seed: seed &+ UInt64(i) * 7 &+ 3, wobble: 1.8))
            }
            p.addPath(Stroke.ribbon(Stroke.line(CGPoint(x: left - thick / 2, y: r.minY + 118), CGPoint(x: left + thick / 2, y: r.minY + 118.5)), width: 3, seed: seed &+ 5))
            return p
        }
    }
}

private struct Keyhole: Shape {
    let seed: UInt64
    func path(in r: CGRect) -> Path {
        var p = Path(ellipseIn: CGRect(x: r.midX - 10, y: r.minY + 3, width: 20.5, height: 20))
        p.addLines([CGPoint(x: r.midX - 4.5, y: r.minY + 19), CGPoint(x: r.midX + 4.5, y: r.minY + 19), CGPoint(x: r.midX + 7.5, y: r.maxY - 1), CGPoint(x: r.midX - 7, y: r.maxY)])
        p.closeSubpath()
        return p
    }
}

/// A circle gone round twice.
private struct PencilRing: Shape {
    let seed: UInt64
    func path(in r: CGRect) -> Path {
        Sketchbook.page("ring", r, [], seed) {
            func round(_ d: Double) -> [CGPoint] {
                let q = r.width / 2 - 8 - d
                return (0...90).map { k in
                    let w = Double(k) / 90 * 2 * Double.pi
                    return CGPoint(x: r.midX + cos(w) * q, y: r.midY + sin(w) * q)
                }
            }
            var p = Stroke.ribbon(round(0), width: 4.6, seed: seed, wobble: 1.4)
            p.addPath(Stroke.ribbon(round(3), width: 1.8, seed: seed &+ 4, wobble: 2.2))
            return p
        }
    }
}

/// Short strokes flying off, the way a comic draws a clang.
private struct Sparks: Shape {
    func path(in r: CGRect) -> Path {
        Sketchbook.page("sparks", r, [], 1) {
            var p = Path(), dice = Dice(12)
            for i in 0..<16 {
                let w = Double(i) / 16 * 2 * Double.pi + dice.around(0.09), half = r.width / 2
                let a = half * (0.8 + dice.around(0.05)), b = half * (i % 2 == 0 ? 0.99 : 0.91)
                let from = CGPoint(x: r.midX + cos(w) * a, y: r.midY + sin(w) * a), to = CGPoint(x: r.midX + cos(w) * b, y: r.midY + sin(w) * b)
                p.addPath(Stroke.ribbon(Stroke.line(from, to), width: 4, seed: UInt64(i) + 3, wobble: 0.5))
            }
            return p
        }
    }
}
