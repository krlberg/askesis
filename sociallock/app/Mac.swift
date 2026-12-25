// Askesis: the Mac tab. Profiles of what to block on this Mac, and locks that turn them on until a time you choose.
// The blocking is done by a background service (macguard.py), which this tab can set up, but not switch off early.

import AppKit
import Security
import SwiftUI

struct MacProfile: Codable, Identifiable, Hashable {
    var id = ""
    var name = ""
    var youtube = "open"  // or "learning", or "blocked"
    var channels = ""
    var items: [String] = []
    var extras: [Extra] = []
    var web = false  // adult sites, in every browser
    var icon: String?  // picked by you, see Platform.icon
    var summary: String?
    var blocks: [String]?  // all of it, by name
    var apps: [String]?
    // While it's locked:
    var since: Double?
    var until: Double?
    var method: String?     // "timer", or sealed: "drand" (a date), "puzzle", "both"
    var lock: String?
    var progress: Double?   // of the puzzle
    var solving: Bool?
    var puzzle: Double?     // its length in seconds
    var timer: PuzzleTimer?

    var usesDate: Bool { method == "drand" || method == "both" }
    var end: Date? { until.map { Date(timeIntervalSince1970: $0) } }
    var filters: Bool { youtube == "learning" || (youtube == "open" && items.contains("music")) }
    var isEmpty: Bool { items.isEmpty && extras.isEmpty && !web && youtube == "open" }
    var body: [String: Any] {
        ["id": id, "name": name, "youtube": youtube, "channels": channels, "items": items, "web": web, "icon": icon ?? "",
         "extras": extras.map { ["id": $0.id, "name": $0.name, "site": $0.site] as [String: Any] }]
    }
}

extension MacProfile {
    /// Its drawing: the one you picked, or one that says what it's for. Anything else gets its first letter.
    var look: Platform {
        Platform(key: "mac-" + id, label: name, monogram: "", mailbox: false, vault: "", passwordWhere: "", site: "", icon: picked)
    }
    var picked: String? {
        if let icon, !icon.isEmpty { return icon }
        if id == "deep-work" { return "mark:briefcase#6A74D8" }
        if web { return items.isEmpty && extras.isEmpty ? "mark:globe#35AFAA" : nil }
        if extras.isEmpty, items == ["music"] { return "mark:note#D9598F" }
        if extras.isEmpty, items.isEmpty, youtube != "open" { return youtube == "learning" ? "mark:book#E0A63A" : "mark:play#D0574B" }
        return nil
    }
}

struct MacStatus: Decodable {
    struct Item: Decodable, Identifiable { var key: String; var label: String; var id: String { key } }
    struct Other: Decodable, Identifiable { var id: String; var name: String; var since: Double?; var until: Double; var method: String?; var puzzle: Double?; var progress: Double?; var solving: Bool?; var timer: PuzzleTimer? }  // locks whose profile is gone
    struct Around: Decodable { var name: String }
    var around: Around?  // a browser that was closed because it went around the web filter
    var service: Bool
    var outdated: Bool
    var profiles: [MacProfile]
    var others: [Other]
    var guards: [OtherLock]
    var items: [Item]
    var install: [String]
    var remove: [String]
    var root: String
    var anyLock: Bool { profiles.contains { $0.until != nil } || !others.isEmpty }
}

extension AppModel {
    func refreshMac() async {
        guard let s = try? await call("mac", as: MacStatus.self) else { return }
        show(mac: s)
        // The service opens a date seal by itself. If that takes long, help it along.
        if s.profiles.contains(where: { $0.usesDate && ($0.end ?? .distantFuture).timeIntervalSinceNow < -30 }), let s = try? await call("mac-open", as: MacStatus.self) { show(mac: s) }
    }

    func mac(_ path: String, _ body: [String: Any], then: @escaping () -> Void = {}) {
        run {
            self.show(mac: try await self.call(path, body, as: MacStatus.self))
            then()
        }
    }

    /// A sealed lock's puzzle: "start" (or resume), "pause", "stop" or "reset".
    func solveMac(_ lock: String, _ what: String) { mac("mac-solve", ["id": lock, "do": what]) }

    private func show(mac s: MacStatus) {
        mac = s
        watchMac(s)
        macTrusted = Trust.accepted(s.root)
    }

    /// Locks a profile. Its open apps are asked to quit the normal way first, so they can save.
    func lockMac(_ p: MacProfile, _ how: [String: Any], _ text: String) {
        macLocking = nil
        locking(p.name, text) {
            self.show(mac: try await self.call("mac-lock", how.merging(["id": p.id]) { a, _ in a }, as: MacStatus.self))
            guard ProcessInfo.processInfo.environment["ASKESIS_GUARD_TEST_PORT"] == nil else { return }  // tests leave your real apps alone
            for app in (p.apps ?? []).flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:)) { app.terminate() }
        }
    }

    /// Installs (or updates) the background service. macOS asks for the password; this app never sees it.
    func setUpMac() {
        guard let s = mac else { return }
        run {
            guard try await Admin.run(s.install, why: "Askesis wants to set up blocking on this Mac.") else { return }
            await self.refreshMac()
            if !self.macTrusted { try await self.trustFilter() }
        }
    }

    func trustMac() { run { try await self.trustFilter() } }

    private func trustFilter() async throws {
        guard let root = mac?.root else { return }
        let done = try await Task.detached { try Trust.accept(root) }.value
        macTrusted = done || Trust.accepted(root)
    }

    func removeMac() {
        guard let s = mac else { return }
        run {
            let cert = Trust.certificate(s.root)
            guard try await Admin.run(s.remove, why: "Askesis wants to remove its blocking from this Mac.") else { return }
            if let cert { await Task.detached { Trust.forget(cert) }.value }
            await self.refreshMac()
        }
    }
}

/// Runs one command as administrator, through macOS's own password window.
enum Admin {
    static func script(_ command: [String], why: String, admin: Bool = true) -> String {
        let shell = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let quoted = { (s: String) in "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "do shell script \(quoted(shell))" + (admin ? " with prompt \(quoted(why)) with administrator privileges" : "")
    }

    /// False if the person cancelled.
    static func run(_ command: [String], why: String) async throws -> Bool {
        let script = script(command, why: why)
        return try await Task.detached {
            let p = Process(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = err
            try p.run()
            let said = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            p.waitUntilExit()
            if p.terminationStatus == 0 { return true }
            if said.contains("-128") { return false }
            let reason = said.components(separatedBy: "execution error: ").last!.replacingOccurrences(of: #" \(-?\d+\)\s*$"#, with: "", options: .regularExpression)
            throw BridgeError(message: reason.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }
}

/// The YouTube filter's certificate: made on this Mac, only good for YouTube, and nobody can sign another with it.
enum Trust {
    static func certificate(_ path: String) -> SecCertificate? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let body = text.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: body).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    static func accepted(_ path: String) -> Bool {
        guard let c = certificate(path) else { return false }
        var settings: CFArray?
        return SecTrustSettingsCopyTrustSettings(c, .user, &settings) == errSecSuccess
    }

    /// macOS asks for the password or Touch ID. False if the person cancelled.
    static func accept(_ path: String) throws -> Bool {
        guard let c = certificate(path) else { throw BridgeError(message: "The YouTube filter's certificate is missing. Set up blocking again.") }
        let added = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: c] as CFDictionary, nil)
        guard added == errSecSuccess || added == errSecDuplicateItem else { throw BridgeError(message: words(added)) }
        let only = [[kSecTrustSettingsPolicy: SecPolicyCreateSSL(true, nil), kSecTrustSettingsResult: SecTrustSettingsResult.trustRoot.rawValue] as [CFString: Any]]
        let r = SecTrustSettingsSetTrustSettings(c, .user, only as CFArray)
        if r == errSecUserCanceled || r == errAuthorizationCanceled { return false }
        guard r == errSecSuccess else { throw BridgeError(message: words(r)) }
        return true
    }

    static func forget(_ c: SecCertificate) {
        SecTrustSettingsRemoveTrustSettings(c, .user)
        SecItemDelete([kSecClass: kSecClassCertificate, kSecValueRef: c] as CFDictionary)
    }

    private static func words(_ s: OSStatus) -> String { SecCopyErrorMessageString(s, nil) as String? ?? "macOS said no (\(s))." }
}

// MARK: - The tab

struct MacView: View {
    @EnvironmentObject var model: AppModel
    @State private var deleting: MacProfile?
    @State private var removing = false
    @State private var solving: MacProfile?

    var body: some View {
        Form {
            if let s = model.mac {
                // Only what has an end to count to: a puzzle lasts until you've solved it.
                let on = s.profiles.filter { $0.since != nil && $0.method != "puzzle" }.sorted { ($0.since ?? 0) < ($1.since ?? 0) }.prefix(2)
                Section {
                    TabHeader(title: "Mac", text: on.isEmpty ? "Lock apps, websites and parts of YouTube until a time you choose." : "", holding: .laptop) {
                        HStack(spacing: 14) { ForEach(on) { TimeWithout(profile: $0, size: on.count == 1 ? 150 : 124) } }
                    }
                }
                if !s.service || s.outdated { setup(s) } else if !model.macTrusted, s.profiles.contains(where: \.filters) { trust }
                if s.anyLock || !s.guards.isEmpty {
                    Section("Locked Now") {
                        ForEach(s.profiles.filter { $0.until != nil }) { locked($0) }
                        ForEach(s.others) { o in
                            let end = Date(timeIntervalSince1970: o.until)
                            LockedRow(name: o.name, text: "", line: [SealWords.line(method: o.method, until: end, puzzle: o.puzzle, progress: o.progress, solving: o.solving == true),
                                                                     SealWords.since(o.since)].compactMap { $0 }.joined(separator: " ")) {
                                if o.method != "puzzle" {
                                    MacCountdown(end: end, sealed: (o.method ?? "timer") != "timer")
                                } else if o.progress == nil {
                                    StartUnlocking(length: o.puzzle ?? 0) { model.solveMac(o.id, $0) }
                                }
                            } items: {
                                MoreNote("Its profile is gone, so it can't\nbe made longer.")
                            } panel: {
                                if o.method == "puzzle", let done = o.progress, done < 1 {
                                    UnlockPanel(progress: done, solving: o.solving == true, timer: o.timer) { model.solveMac(o.id, $0) }
                                }
                            }
                        }
                        if let name = s.around?.name {
                            Text("\(name) was closed: it went around the web filter. Turn off the VPN or proxy inside it. One in System Settings, or a VPN app, is fine.")
                                .foregroundStyle(Ink.soft)
                        }
                        ForEach(s.guards) { lock in OtherLockRow(lock: lock) { model.mac("other-solve", ["id": lock.id, "do": $0]) } }
                    }
                }
                Section("Profiles") {
                    ForEach(s.profiles.filter { $0.until == nil }) { row($0, s) }
                    Button("New Profile…") { model.macEditing = MacProfile() }
                }
                if s.service && !s.outdated && !s.anyLock {
                    Section {
                        LabeledContent {
                            Button("Remove…") { removing = true }.controlSize(.small)
                        } label: {
                            Text("Mac Blocking")
                            Text("The background service that keeps your locks on.")
                        }
                    }
                }
            } else {
                Section { PencilWait().frame(maxWidth: .infinity) }
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshMac()
                // A lock that's about to end is looked at right when it does.
                let next = (model.mac?.profiles ?? []).compactMap(\.end).map(\.timeIntervalSinceNow).filter { $0 > 0 }.min() ?? 10
                try? await Task.sleep(for: .seconds(min(10, next + 1)))
            }
        }
        .sheet(item: $model.macEditing) { MacProfileSheet(profile: $0).environmentObject(model) }
        .sheet(item: $model.macLocking) { MacLockSheet(profile: $0).environmentObject(model) }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let d = deleting { model.mac("mac-delete", ["id": d.id]) } }
        }
        .confirmationDialog("Start unlocking?", isPresented: Binding(get: { solving != nil }, set: { if !$0 { solving = nil } })) {
            Button("Start Unlocking") { if let s = solving { model.solveMac(s.lock ?? "", "start") } }
        } message: {
            Text(StartUnlocking.message(solving?.puzzle ?? 0))
        }
        .confirmationDialog("Remove Mac blocking?", isPresented: $removing) {
            Button("Remove") { model.removeMac() }
        } message: {
            Text("This takes the background service off your Mac, so nothing can be locked here until you set it up again. Your profiles stay.")
        }
    }

    private func setup(_ s: MacStatus) -> some View {
        Section {
            LabeledContent {
                Button(s.outdated ? "Update…" : "Set Up…") { model.setUpMac() }.buttonStyle(.shaded).disabled(model.busy)
            } label: {
                Text(s.outdated ? "Update Blocking" : "Set Up Blocking")
                Text(s.outdated ? "macOS asks for your password." : "Once. macOS asks for your password.")
            }
        } footer: {
            Text(s.outdated ? "Locks that are on stay on." : "It adds a small background service, so a lock holds even when Askesis is closed.")
        }
    }

    private var trust: some View {
        Section {
            LabeledContent {
                Button("Allow…") { model.trustMac() }.disabled(model.busy)
            } label: {
                Text("Allow the YouTube Filter")
                Text("Without this, YouTube won't open during a filtered lock.")
            }
        }
    }

    private func locked(_ p: MacProfile) -> some View {
        LockedRow(name: p.name, text: p.summary ?? "", line: [SealWords.line(method: p.method, until: p.end, puzzle: p.puzzle, progress: p.progress, solving: p.solving == true),
                                                              SealWords.since(p.since)].compactMap { $0 }.joined(separator: " "),
                  tile: p.method == "puzzle" ? nil : p.look) {
            if p.method != "puzzle" {
                MacCountdown(end: p.end ?? .distantFuture, sealed: p.usesDate)
            } else if p.progress == nil {
                StartUnlocking(length: p.puzzle ?? 0) { model.solveMac(p.lock ?? "", $0) }
            }
        } items: {
            items(p)
        } panel: {
            // Its puzzle, once started. (Of a date with a backup puzzle too, if you asked for that.)
            if p.solving == true || p.method == "puzzle" || (p.end ?? .distantFuture) < model.now, let done = p.progress, done < 1 {
                UnlockPanel(progress: done, solving: p.solving == true, timer: p.timer) { model.solveMac(p.lock ?? "", $0) }
            }
        }
    }

    private func row(_ p: MacProfile, _ s: MacStatus) -> some View {
        HStack(spacing: 13) {
            PlatformTile(platform: p.look, size: 27)
            LabeledContent {
                HStack(spacing: 10) {
                    Button("Lock…") { model.macLocking = p }.disabled(!s.service || s.outdated)
                    MoreButton(name: p.name) { items(p) }
                }
            } label: {
                Text(p.name)
                Text(p.summary ?? "")
            }
        }
        .contextMenu { items(p) }
    }

    @ViewBuilder private func items(_ p: MacProfile) -> some View {
        if p.until != nil {
            Button("Make It Longer…") { model.macLocking = p }
            if p.method == "both", p.progress == nil, (p.end ?? .distantFuture) < model.now {  // drand didn't open it
                Button("Unlock with the Puzzle…") { solving = p }
            }
        } else {
            Button("Edit…") { model.macEditing = p }
            Button("Duplicate…") { var c = p; c.icon = p.picked; c.id = ""; c.name += " 2"; model.macEditing = c }
            Divider()
            MoreDelete("Delete…") { deleting = p }
        }
    }
}

/// How long you've been without what a profile blocks. The ring is full when the lock ends.
struct TimeWithout: View {
    let profile: MacProfile
    let size: Double

    var body: some View {
        let since = Date(timeIntervalSince1970: profile.since ?? 0)
        VStack(spacing: 6) {
            TimelineView(.periodic(from: since, by: 1)) { t in
                let gone = max(0, Int(t.date.timeIntervalSince(since))), days = gone / 86400
                let clock = String(format: "%d:%02d:%02d", gone % 86400 / 3600, gone % 3600 / 60, gone % 60)
                ZStack {
                    PencilDial(fraction: fraction(t.date))
                    VStack(spacing: 0) {
                        if days > 0 {
                            Text(days == 1 ? "1 day" : "\(days) days").font(.hand(size * 0.17))
                            Text(clock).font(.text(size * 0.1)).monospacedDigit()
                        } else {
                            Text(clock).font(.hand(size * 0.19)).monospacedDigit()
                        }
                        Text("without it").font(.text(size * 0.087)).foregroundStyle(Ink.soft)
                    }
                    .foregroundStyle(Ink.dark).lineLimit(1).minimumScaleFactor(0.6).frame(width: size * 0.7)
                }
                .accessibilityElement()
                .accessibilityLabel("\(Words.left(Double(gone))) without \(profile.name)")
            }
            .frame(width: size, height: size)
            Text(profile.name).foregroundStyle(Ink.soft).lineLimit(1).frame(width: size).accessibilityHidden(true)
        }
    }

    private func fraction(_ now: Date) -> Double {
        guard let from = profile.since, let to = profile.until, to > from else { return 0 }
        return (now.timeIntervalSince1970 - from) / (to - from)
    }
}

/// What's left of a lock: a running countdown on its last day, before that its date.
struct MacCountdown: View {
    @EnvironmentObject var model: AppModel
    let end: Date
    let sealed: Bool

    var body: some View {
        let left = end.timeIntervalSince(model.now)
        HStack(spacing: 7) {
            MarkView(mark: sealed ? .lock : .clock, size: 15)
            if end <= Date() {
                Text("Opening…").foregroundStyle(Ink.soft)
            } else if left < 86400 {
                Text(timerInterval: Date()...end, countsDown: true).monospacedDigit().foregroundStyle(Ink.dark).highlighted(seed: 31)
            } else {
                Text(Words.shortDate(end)).foregroundStyle(Ink.soft).highlighted(seed: 31)
            }
        }
        .help("Locked until \(Words.when(end))")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Locked until \(Words.when(end))")
    }
}

// MARK: - Making a profile

/// The apps on this Mac, to find one by the name you type.
enum MacApps {
    static func all() -> [Extra] {
        let home = NSHomeDirectory(), fm = FileManager.default
        var out: [String: Extra] = [:]
        for root in ["/Applications", "/Applications/Utilities", home + "/Applications", "/System/Applications"] {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
                let path = root + "/" + name
                let inside = name.hasSuffix(".app") ? [path] : ((try? fm.contentsOfDirectory(atPath: path)) ?? []).filter { $0.hasSuffix(".app") }.map { path + "/" + $0 }
                for p in inside {
                    guard let id = Bundle(path: p)?.bundleIdentifier, out[id] == nil else { continue }
                    out[id] = Extra(id: id, name: String((p as NSString).lastPathComponent.dropLast(4)), site: false)
                }
            }
        }
        return out.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct MacProfileSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var profile: MacProfile
    @State private var typed = ""
    @State private var note: String?
    @State private var installed: [Extra] = []
    @State private var offered: [Extra] = []  // things you added stay on the list, ticked or not

    var body: some View {
        SheetForm(title: profile.id.isEmpty ? "New Profile" : "Edit Profile", platform: profile.look,
                  iconPicker: Binding(get: { profile.icon ?? "" }, set: { profile.icon = $0 }), primary: "Save",
                  primaryDisabled: model.busy || profile.name.trimmingCharacters(in: .whitespaces).isEmpty || (profile.isEmpty && word.isEmpty),
                  action: { add(); if word.isEmpty { save() } }) {  // what you were still typing counts too
            Section {
                PencilField(title: "Name", text: $profile.name, prompt: "Studying")
                PencilPicker(title: "YouTube", selection: $profile.youtube.animation(.smooth(duration: 0.2)),
                             options: [("open", "Allowed"), ("learning", "Learning Only"), ("blocked", "Blocked")])
                if profile.youtube == "learning" {
                    PencilField(title: "Also Allow", text: $profile.channels, prompt: "@channel, @another")
                }
            } footer: {
                if profile.youtube == "learning" {
                    Text("Education and science videos play. The home feed and Shorts are hidden.")
                } else if profile.youtube == "open", profile.items.contains("music") {
                    Text("Music videos are blocked too.")
                }
            }
            Section("Block") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(model.mac?.items ?? []) { item in
                        Toggle(item.label, isOn: Binding(get: { profile.items.contains(item.key) },
                                                         set: { if $0 { profile.items.append(item.key) } else { profile.items.removeAll { $0 == item.key } } }))
                    }
                    Toggle("Adult Sites", isOn: $profile.web.animation(.smooth(duration: 0.2)))
                }
                .padding(.vertical, 4)
                ExtraGrid(extras: offered) { x in
                    ExtraTick(extra: x, on: Binding(get: { profile.extras.contains(x) },
                                                    set: { if $0 { profile.extras.append(x) } else { profile.extras.removeAll { $0 == x } } })) {
                        offered.removeAll { $0 == x }; profile.extras.removeAll { $0 == x }
                    }
                }
                if profile.web {
                    Text("Adult sites are blocked in every browser, new ones too. VPN apps and a proxy in System Settings keep working, but not one inside a browser.")
                        .foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    PencilField(title: "Add", text: $typed, prompt: "Any app, or example.com").onSubmit(add)
                    Button("Add") { add() }.controlSize(.small).disabled(word.isEmpty)
                }
                ForEach(matches) { app in
                    HStack {
                        Text(app.name).lineLimit(1)
                        Spacer()
                        Button("Block") { take(app) }.controlSize(.small)
                    }
                }
                if let note { Text(note).foregroundStyle(Ink.soft) }
            }
        }
        .onAppear { offered = profile.extras }
        .task { installed = await Task.detached { MacApps.all() }.value }
        .onChange(of: typed) { _, _ in note = nil }
    }

    private var word: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Apps whose name has what you're typing, the ones that start with it first.
    private var matches: [Extra] {
        let w = word.lowercased()
        guard w.count > 1, !w.contains(".") else { return [] }
        let hits = installed.filter { $0.name.lowercased().contains(w) && !profile.extras.contains($0) }
        return Array((hits.filter { $0.name.lowercased().hasPrefix(w) } + hits.filter { !$0.name.lowercased().hasPrefix(w) }).prefix(4))
    }

    private func add() {
        let w = word
        guard !w.isEmpty else { return }
        if let known = model.mac?.items.first(where: { $0.label.lowercased() == w.lowercased() }) {
            if !profile.items.contains(known.key) { profile.items.append(known.key) }
            typed = ""
        } else if ["youtube", "youtube.com", "www.youtube.com"].contains(w.lowercased()) {
            profile.youtube = "blocked"
            typed = ""
        } else if w.contains("."), !w.contains(" ") {
            if let site = Extra.website(w) { take(site) } else { note = "That isn't a website address." }
        } else if let app = matches.first(where: { $0.name.lowercased() == w.lowercased() }) ?? (matches.count == 1 ? matches[0] : nil) {
            take(app)
        } else {
            note = matches.isEmpty ? "No app called “\(w)” on this Mac. For a website, type its address." : "Which one?"
        }
    }

    private func take(_ x: Extra) {
        if !offered.contains(x) { offered.append(x) }
        if !profile.extras.contains(x) { profile.extras.append(x) }
        typed = ""
    }

    private func save() { model.mac("mac-save", ["profile": profile.body]) { dismiss() } }
}

// MARK: - Locking

struct MacLockSheet: View {
    @EnvironmentObject var model: AppModel
    let profile: MacProfile
    @State private var ends = "after"  // a time, "on" a date, or once a "puzzle" is solved
    @State private var minutes = UserDefaults.standard.object(forKey: "macLockMinutes") as? Int ?? 60
    @State private var date = Date().addingTimeInterval(86400)
    @State var seal = "timer"  // or "both": by date, with a backup puzzle
    @State private var asking = false

    private static let most = 90 * 1440
    /// Where the time starts: now, or where the lock that's on would end.
    private var from: Date { max(profile.end ?? .distantPast, Date()) }
    private var longer: Bool { profile.end != nil }
    /// Only a puzzle opens it already. Then the only way to make it longer is more puzzle.
    private var adding: Bool { profile.method == "puzzle" }
    private var method: String { adding || ends == "puzzle" ? "puzzle" : seal }
    private var byDate: Bool { !adding && ends == "on" }
    private var until: Date { byDate ? date : from.addingTimeInterval(Double(minutes) * 60) }
    private var length: Double { adding ? (profile.puzzle ?? 0) + Double(minutes) * 60 : max(60, until.timeIntervalSinceNow) }

    private var problem: String? {
        if !byDate, minutes < 5 { return "At least 5 minutes." }
        return length > Double(Self.most) * 60 + 30 ? "90 days at most." : nil
    }

    var body: some View {
        SheetForm(title: longer ? "Make It Longer" : "Lock \(profile.name)", primary: "Lock…", primaryDisabled: model.busy || problem != nil, action: { asking = true }) {
            Section {
                if !adding {
                    PencilPicker(title: "Ends", selection: $ends.animation(.smooth(duration: 0.2)),
                                 options: [("after", "After a Time"), ("on", "On a Date"), ("puzzle", "Just a Puzzle")])
                }
                if byDate {
                    PencilDate(title: "Until", date: $date, lowest: from.addingTimeInterval(300))
                } else {
                    PencilLength(title: longer ? "Add" : method == "puzzle" ? "Puzzle" : "Lock For", minutes: $minutes, most: Self.most, first: true)
                }
                if method != "puzzle" {
                    PencilPicker(title: "Seal", selection: $seal.animation(.smooth(duration: 0.2)), options: [("timer", "None, Just a Timer"), ("both", "By Date")])
                }
            } footer: {
                if let problem { Text(problem).foregroundStyle(Ink.red) } else { Text(explanation) }
            }
        }
        .onAppear { if longer { minutes = 60; date = from.addingTimeInterval(86400) } }
        .confirmationDialog(adding ? "Make the puzzle \(Words.length(length)) long?" : method == "puzzle" ? "Lock with a puzzle of \(Words.length(length))?" : "Lock until \(Words.when(until))?", isPresented: $asking) {
            Button("Lock") {
                var how: [String: Any] = ["method": method]
                if adding { how["add"] = true; how["seconds"] = Double(minutes) * 60 } else if byDate || longer { how["until"] = until.timeIntervalSince1970 } else { how["seconds"] = Double(minutes) * 60 }
                if !byDate, !longer { UserDefaults.standard.set(minutes, forKey: "macLockMinutes") }  // offered again next time
                model.lockMac(profile, how, SealWords.locked(until: method == "puzzle" ? nil : until, puzzle: length))
            }
        } message: {
            Text(SealWords.blocks(profile.blocks ?? []) + "You can't end it early. Save your work first: blocked apps will close.")
        }
    }

    private var explanation: String {
        switch method {
        case "puzzle" where adding: return "More computing on top of the \(Words.length(profile.puzzle ?? 0)) it takes now. What's solved already still counts."
        case "puzzle": return "That much computing, once you start unlocking. Sleep doesn't count. No date service."
        case "both": return "The key is published on that date, not before. A puzzle as long as the lock is kept too, in case the date service ever stops."
        default: return "Counts down and ends by itself."
        }
    }
}
