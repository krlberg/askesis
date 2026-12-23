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
    var summary: String?
    var until: Double?
    var apps: [String]?

    var end: Date? { until.map { Date(timeIntervalSince1970: $0) } }
    var filters: Bool { youtube == "learning" || (youtube == "open" && items.contains("music")) }
    var isEmpty: Bool { items.isEmpty && extras.isEmpty && youtube == "open" }
    var body: [String: Any] {
        ["id": id, "name": name, "youtube": youtube, "channels": channels, "items": items,
         "extras": extras.map { ["id": $0.id, "name": $0.name, "site": $0.site] as [String: Any] }]
    }
}

struct MacStatus: Decodable {
    struct Item: Decodable, Identifiable { var key: String; var label: String; var id: String { key } }
    struct Other: Decodable, Identifiable { var id: String; var name: String; var until: Double }
    var service: Bool
    var outdated: Bool
    var adult: Bool
    var profiles: [MacProfile]
    var others: [Other]
    var items: [Item]
    var install: [String]
    var remove: [String]
    var root: String
    var anyLock: Bool { profiles.contains { $0.until != nil } || !others.isEmpty }
}

extension AppModel {
    func refreshMac() async {
        if let s = try? await call("mac", as: MacStatus.self) { show(mac: s) }
    }

    func mac(_ path: String, _ body: [String: Any], then: @escaping () -> Void = {}) {
        run {
            self.show(mac: try await self.call(path, body, as: MacStatus.self))
            then()
        }
    }

    private func show(mac s: MacStatus) {
        mac = s
        macTrusted = Trust.accepted(s.root)
    }

    /// Locks a profile. Its open apps are asked to quit the normal way first, so they can save.
    func lockMac(_ p: MacProfile, until: Date) {
        mac("mac-lock", ["id": p.id, "until": until.timeIntervalSince1970]) {
            self.macLocking = nil
            Epictetus.smile()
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

    var body: some View {
        Form {
            if let s = model.mac {
                Section { header }
                if !s.service || s.outdated { setup(s) } else if !model.macTrusted, s.profiles.contains(where: \.filters) { trust }
                Section("Profiles") {
                    ForEach(s.profiles) { row($0, s) }
                    ForEach(s.others) { o in
                        LabeledContent(o.name) { LockedUntil(date: Date(timeIntervalSince1970: o.until)) }
                    }
                    Button("New Profile…") { model.macEditing = MacProfile() }
                }
                if s.adult {
                    Section("Always On") {
                        LabeledContent {
                            MarkView(mark: .ok, size: 18)
                        } label: {
                            Text("Adult Websites")
                            Text("Your Mac's own filter. Askesis leaves it alone.")
                        }
                    }
                }
                if s.service && !s.outdated && !s.anyLock {
                    Section {
                        LabeledContent("Mac Blocking") { Button("Remove…") { removing = true }.controlSize(.small) }
                    }
                }
            } else {
                Section { PencilWait().frame(maxWidth: .infinity) }
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshMac()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .sheet(item: $model.macEditing) { MacProfileSheet(profile: $0).environmentObject(model) }
        .sheet(item: $model.macLocking) { MacLockSheet(profile: $0).environmentObject(model) }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let d = deleting { model.mac("mac-delete", ["id": d.id]) } }
        }
        .confirmationDialog("Remove Mac blocking?", isPresented: $removing) {
            Button("Remove") { model.removeMac() }
        } message: {
            Text("Your profiles stay. You can set it up again at any time.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            MarkView(mark: .laptop, size: 118, colour: 0xF0A35E).frame(width: 120)
            VStack(alignment: .leading, spacing: 6) {
                Text("Mac").font(.hand(42))
                Text("Lock apps, websites and parts of YouTube until a time you choose.")
                    .font(.text(14.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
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

    private func row(_ p: MacProfile, _ s: MacStatus) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                if let end = p.end {
                    if end.timeIntervalSince(model.now) < 86400 {
                        HStack(spacing: 7) {
                            MarkView(mark: .lock, size: 15)
                            Text("until \(Words.time(end))").foregroundStyle(Ink.dark).highlighted(seed: p.id.seed)
                        }
                    } else {
                        LockedUntil(date: end)
                    }
                } else {
                    Button("Lock…") { model.macLocking = p }.disabled(!s.service || s.outdated)
                }
                Menu { items(p) } label: { MarkView(mark: .dots, size: 18) }
                    .menuStyle(.button).buttonStyle(.bare).menuIndicator(.hidden).fixedSize()
                    .help("More for \(p.name)").accessibilityLabel("More for \(p.name)")
            }
        } label: {
            Text(p.name)
            Text(p.summary ?? "")
        }
        .contextMenu { items(p) }
    }

    @ViewBuilder private func items(_ p: MacProfile) -> some View {
        if p.until != nil {
            Button("Make It Longer…") { model.macLocking = p }
        } else {
            Button("Edit…") { model.macEditing = p }
            Button("Duplicate…") { var c = p; c.id = ""; c.name += " 2"; model.macEditing = c }
            Divider()
            Button("Delete…") { deleting = p }
        }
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
        SheetForm(title: profile.id.isEmpty ? "New Profile" : "Edit Profile", primary: "Save",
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
                if profile.youtube == "learning" { Text("Education and science videos play. The home feed and Shorts are hidden.") }
            }
            Section("Block") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(model.mac?.items ?? []) { item in
                        Toggle(item.label, isOn: Binding(get: { profile.items.contains(item.key) },
                                                         set: { if $0 { profile.items.append(item.key) } else { profile.items.removeAll { $0 == item.key } } }))
                    }
                    ForEach(offered) { x in
                        Toggle(isOn: Binding(get: { profile.extras.contains(x) },
                                             set: { if $0 { profile.extras.append(x) } else { profile.extras.removeAll { $0 == x } } })) {
                            Text(x.name).lineLimit(1).truncationMode(.middle)
                        }
                        .help(x.site ? "Website" : "App only. Add its website too if it has one.")
                    }
                }
                .padding(.vertical, 4)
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
    @State private var minutes = 60
    @State private var date = Date().addingTimeInterval(86400)
    @State private var asking = false

    private static let lengths: [(Int, String)] = [(15, "15 Minutes"), (30, "30 Minutes"), (60, "1 Hour"), (120, "2 Hours"), (240, "4 Hours"), (480, "8 Hours"),
                                                   (1440, "1 Day"), (4320, "3 Days"), (10080, "1 Week"), (43200, "30 Days"), (129600, "90 Days"), (0, "Until a Date…")]
    /// What would actually make the lock longer.
    private var choices: [(Int, String)] {
        guard let end = profile.end else { return Self.lengths }
        return Self.lengths.filter { $0.0 == 0 || Date().addingTimeInterval(Double($0.0) * 60) > end.addingTimeInterval(300) }
    }
    private var until: Date { minutes == 0 ? date : Date().addingTimeInterval(Double(minutes) * 60) }

    var body: some View {
        SheetForm(title: profile.end == nil ? "Lock \(profile.name)" : "Make It Longer", primary: "Lock", primaryDisabled: model.busy, action: { asking = true }) {
            Section {
                PencilPicker(title: "Lock For", selection: $minutes.animation(.smooth(duration: 0.2)), options: choices)
                if minutes == 0 {
                    PencilDate(title: "Until", date: $date, lowest: max(profile.end ?? .distantPast, Date().addingTimeInterval(300)))
                }
            } footer: {
                Text(profile.summary ?? "")
            }
        }
        .onAppear { if !choices.contains(where: { $0.0 == minutes }) { minutes = choices.first?.0 ?? 0 }; if let e = profile.end, date < e { date = e.addingTimeInterval(86400) } }
        .confirmationDialog("Lock until \(Words.when(until))?", isPresented: $asking) {
            Button("Lock") { model.lockMac(profile, until: until) }
        } message: {
            Text("You can't end it early. Save your work first: blocked apps will close.")
        }
    }
}
