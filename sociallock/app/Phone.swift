// Askesis: the iPhone and iPad tabs. They make a lock (a configuration profile), hand it over with a QR code, and show
// what's locked until when. The device enforces it and removes it by itself.

import CoreImage.CIFilterBuiltins
import SwiftUI

enum Handheld: String, Identifiable {
    case iphone, ipad
    var id: String { rawValue }
    var name: String { self == .ipad ? "iPad" : "iPhone" }
}

struct PhoneStatus: Decodable {
    struct App: Decodable, Identifiable { var key: String; var label: String; var id: String { key } }
    struct Lock: Decodable, Identifiable {
        var id: String; var label: String; var until: Double; var state: String
        var since: Double?; var puzzle: Double?; var no_new_apps: Bool?
        var end: Date { Date(timeIntervalSince1970: until) }
    }
    struct Link: Decodable { var id: String; var url: String; var expires: Double; var fetched: Bool }
    var ready: Bool
    var link: Link?
    var locks: [Lock]
    var others: [OtherLock]
    var apps: [App]
    func first(_ state: String) -> Lock? { locks.first { $0.state == state } }
}

private struct PhonePassword: Decodable { var password: String }

extension AppModel {
    func phone(_ d: Handheld, _ path: String, _ body: [String: Any] = [:]) {
        run { self.show(d, try await self.call(path, body.merging(["device": d.rawValue]) { a, _ in a }, as: PhoneStatus.self)) }
    }

    /// It's installed there, so it's on.
    func phoneInstalled(_ d: Handheld, _ lock: PhoneStatus.Lock) {
        phoneInstalling = nil
        locking(d.name, SealWords.locked(until: lock.end, puzzle: 0)) {
            self.show(d, try await self.call("phone-confirm", ["id": lock.id, "device": d.rawValue], as: PhoneStatus.self))
        }
    }

    private func show(_ d: Handheld, _ s: PhoneStatus) {
        phones[d] = s
        watchPhone(d, s)
    }

    func refreshPhone(_ d: Handheld) async {
        if let s = try? await call("phone", ["device": d.rawValue], as: PhoneStatus.self) { show(d, s) }
    }

    func phonePassword(_ id: String) {
        run { self.phonePasswordText = try await self.call("phone-password", ["id": id], as: PhonePassword.self).password }
    }
}

struct PhoneView: View {
    let device: Handheld
    @EnvironmentObject var model: AppModel
    @State private var showingSteps = false

    var body: some View {
        Form {
            if let s = model.phones[device] {
                Section {
                    TabHeader(title: device.name, text: s.first("on") == nil ? "Lock apps and websites until a time you choose." : "", holding: device == .ipad ? .tablet : .phone) {
                        if let lock = s.first("on"), let since = lock.since {
                            TimeWithout(profile: MacProfile(name: "\(device.name) Lock", since: since, until: lock.until, method: "both"), size: 150)
                        }
                    }
                }
                if s.first("on") != nil || !s.others.isEmpty {
                    Section("Locked Now") {
                        if let lock = s.first("on") { active(lock) }
                        ForEach(s.others) { lock in OtherLockRow(lock: lock) { model.phone(device, "other-solve", ["id": lock.id, "do": $0]) } }
                    }
                }
                if !s.ready {
                    setup
                } else {
                    if let lock = s.first("waiting"), model.phoneInstalling != device { unanswered(lock) }
                    if s.first("on") == nil && s.first("waiting") == nil {
                        Section {
                            Button("New \(device.name) Lock…") { model.phoneMaking = device }
                        } footer: {
                            Text(s.first("ended") == nil ? "Start with a 15-minute test." : "")
                        }
                    }
                    ended(s.locks.filter { $0.state == "ended" })
                    Section {
                        LabeledContent(device.name) {
                            Button("Setup Steps…") { showingSteps = true }.controlSize(.small)
                        }
                    }
                }
            } else {
                Section { PencilWait().frame(maxWidth: .infinity) }
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshPhone(device)
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .sheet(isPresented: $showingSteps) { PhoneSetupSheet(device: device).environmentObject(model) }
        .sheet(item: $model.phoneMaking) { NewPhoneLockSheet(device: $0).environmentObject(model) }
        .sheet(item: $model.phoneInstalling) { InstallPhoneLockSheet(device: $0).environmentObject(model) }
        .alert("Removal Password", isPresented: Binding(get: { model.phonePasswordText != nil },
                                                        set: { if !$0 { model.phonePasswordText = nil } })) {
            Button("Done") {}
        } message: {
            Text("\(model.phonePasswordText ?? "")\n\nOn the \(device.name): Settings, General, VPN & Device Management, Askesis lock, Remove Profile.")
        }
    }

    private var setup: some View {
        Section {
            LabeledContent {
                Button("Show Steps…") { showingSteps = true }
            } label: {
                Text("Set Up Your \(device.name)")
                Text("Once. It erases the \(device.name), so back it up first.")
            }
        } footer: {
            Text("You'll manage it like an organization does. Without this, it ignores app blocks.")
        }
    }

    private func active(_ lock: PhoneStatus.Lock) -> some View {
        LockedRow(name: "Askesis Lock", text: lock.label + (lock.no_new_apps == true ? ". App Store hidden" : ""),
                  line: [SealWords.line(method: "both", until: lock.end, puzzle: lock.puzzle), SealWords.since(lock.since)].compactMap { $0 }.joined(separator: " ")) {
            MacCountdown(end: lock.end, sealed: true)
        } items: {
            MoreNote("When it ends, you can make a new one.\nThe \(device.name) can't make it longer.")
        } panel: {}
    }

    private func unanswered(_ lock: PhoneStatus.Lock) -> some View {
        Section {
            LabeledContent {
                HStack {
                    Button("No") { model.phone(device, "phone-discard", ["id": lock.id]) }
                    Button("Yes") { model.phoneInstalled(device, lock) }
                }
            } label: {
                Text("Did you install this lock?")
                Text(lock.label)
            }
        } footer: {
            Text("Check on the \(device.name): Settings, General, VPN & Device Management.")
        }
    }

    @ViewBuilder private func ended(_ locks: [PhoneStatus.Lock]) -> some View {
        if !locks.isEmpty {
            Section {
                ForEach(locks.prefix(5)) { lock in
                    LabeledContent {
                        Button("Still Locked?") { model.phonePassword(lock.id) }.controlSize(.small)
                    } label: {
                        Text(lock.label)
                        Text("Ended \(Words.when(lock.end))")
                    }
                }
            } header: {
                Text("Ended")
            } footer: {
                Text("If it didn't unlock by itself, Still Locked? shows the password that removes the lock.")
            }
        }
    }
}

/// Something you typed yourself: a website, or an app found in the App Store.
struct Extra: Codable, Identifiable, Hashable {
    let id: String  // the address, or the app's bundle ID
    let name: String
    let site: Bool

    /// "https://www.example.com/page" is example.com. Nil if it isn't an address at all.
    static func website(_ typed: String) -> Extra? {
        var host = typed.lowercased()
        if let r = host.range(of: "://") { host = String(host[r.upperBound...]) }
        host = String(host.prefix { !"/:?#".contains($0) })
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        guard host.wholeMatch(of: #/([a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9\-]{1,62}/#) != nil else { return nil }
        return Extra(id: host, name: host, site: true)
    }

    static func saved(_ d: Handheld) -> [Extra] {
        UserDefaults.standard.data(forKey: key(d)).flatMap { try? JSONDecoder().decode([Extra].self, from: $0) } ?? []
    }
    static func save(_ list: [Extra], _ d: Handheld) { UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key(d)) }
    private static func key(_ d: Handheld) -> String { d == .ipad ? "ipadExtras" : "phoneExtras" }
}

/// The ones you added, with room for long addresses. Nothing at all if there are none.
struct ExtraGrid<Tick: View>: View {
    let extras: [Extra]
    @ViewBuilder let tick: (Extra) -> Tick
    var body: some View {
        if !extras.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 20, alignment: .leading)], alignment: .leading, spacing: 10) { ForEach(extras) { tick($0) } }
                .padding(.vertical, 4)
        }
    }
}

/// An app or website you added: tick it, or take it off again.
struct ExtraTick: View {
    let extra: Extra
    @Binding var on: Bool
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 2) {
            Toggle(isOn: $on) { Text(extra.name).lineLimit(1).truncationMode(.middle) }
                .help(extra.site ? "\(extra.name), a website" : "App only. Add its website too if it has one.")
            Button(action: remove) { MarkView(mark: .cross, size: 12) }
                .buttonStyle(.bare).help("Remove \(extra.name)").accessibilityLabel("Remove \(extra.name)")
        }
        .contextMenu { Button("Remove from List", action: remove) }
    }
}

/// Apple's public App Store search. It only gets the name you typed, and only when you ask.
enum AppStore {
    struct Found: Decodable, Identifiable {
        let bundleId: String, trackName: String, sellerName: String?
        var id: String { bundleId }
        /// "Duolingo: Language Lessons" is just Duolingo.
        var name: String { trackName.components(separatedBy: CharacterSet(charactersIn: ":|")).first!.components(separatedBy: " - ").first!.components(separatedBy: " – ").first!.trimmingCharacters(in: .whitespaces) }
    }
    private struct Reply: Decodable { let results: [Found] }

    /// An iPad runs iPhone apps too, so there both kinds are looked up.
    static func find(_ name: String, for d: Handheld = .iphone) async throws -> [Found] {
        guard d == .ipad else { return try await find(name, "software") }
        async let own = find(name, "iPadSoftware"), phone = find(name, "software")
        var seen = Set<String>()
        return Array(try await (own + phone).filter { seen.insert($0.bundleId).inserted }.prefix(5))
    }

    private static func find(_ name: String, _ kind: String) async throws -> [Found] {
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: name), .init(name: "entity", value: kind), .init(name: "limit", value: "4"),
                        .init(name: "country", value: Locale.current.region?.identifier ?? "US")]
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: u.url!)
        return try JSONDecoder().decode(Reply.self, from: data).results
    }
}

struct NewPhoneLockSheet: View {
    let device: Handheld
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var picked: Set<String> = []
    @State private var extras: [Extra] = []
    @State private var typed = ""
    @State private var found: [AppStore.Found] = []
    @State private var note: String?  // what the search says
    @State private var minutes = 15
    @State private var noNewApps = false
    @State private var asking = false
    @State private var making = false

    static let limits = 10...43200  // minutes, see phone.py

    var body: some View {
        SheetForm(title: "New \(device.name) Lock", primary: making ? "Preparing…" : "Continue",
                  primaryDisabled: making || (picked.isEmpty && word.isEmpty) || !Self.limits.contains(minutes),
                  action: { if word.isEmpty { asking = true } else { add() } }) {
            Section("Apps and Websites") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(model.phones[device]?.apps ?? []) { app in
                        Toggle(app.label, isOn: Binding(get: { picked.contains(app.key) },
                                                        set: { if $0 { picked.insert(app.key) } else { picked.remove(app.key) } }))
                    }
                }
                .padding(.vertical, 4)
                ExtraGrid(extras: extras) { x in
                    ExtraTick(extra: x, on: Binding(get: { picked.contains(x.id) },
                                                    set: { if $0 { picked.insert(x.id) } else { picked.remove(x.id) } })) { forget(x) }
                }
                HStack(spacing: 10) {
                    PencilField(title: "Add", text: $typed, prompt: "Any app, or example.com").onSubmit(add)
                    Button("Add") { add() }.controlSize(.small).disabled(word.isEmpty)
                }
                ForEach(found) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name).lineLimit(1)
                            Text(app.sellerName ?? "").font(.text(13)).foregroundStyle(Ink.soft).lineLimit(1)
                        }
                        Spacer()
                        Button("Block") { take(Extra(id: app.bundleId, name: app.name, site: false)) }.controlSize(.small)
                    }
                }
                if let note { Text(note).foregroundStyle(Ink.soft) }
            }
            Section {
                Toggle(isOn: $noNewApps) {
                    Text("Hide the App Store")
                    Text("No new apps can be installed while it's locked.")
                }
                PencilLength(title: "Lock For", minutes: $minutes, most: Self.limits.upperBound)
            } footer: {
                if !Self.limits.contains(minutes) { Text("Between 10 minutes and 30 days.").foregroundStyle(Ink.red) }
            }
        }
        .onAppear { extras = Extra.saved(device) }
        .confirmationDialog("Lock for \(Words.length(Double(minutes) * 60))?", isPresented: $asking) {
            Button("Make the Lock") { make() }
        } message: {
            Text(SealWords.blocks(chosen) + "Once it's installed on the \(device.name), you can't end it early.")
        }
    }

    private var word: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var chosen: [String] { (model.phones[device]?.apps ?? []).filter { picked.contains($0.key) }.map(\.label) + extras.filter { picked.contains($0.id) }.map(\.name) }

    /// A website goes straight on the list; an app is looked up first.
    private func add() {
        let w = word
        guard !w.isEmpty else { return }
        found = []; note = nil
        if let known = model.phones[device]?.apps.first(where: { $0.label.lowercased() == w.lowercased() }) {
            picked.insert(known.key); typed = ""
        } else if w.contains("."), !w.contains(" ") {
            guard let site = Extra.website(w) else { note = "That isn't a website address."; return }
            take(site)
        } else {
            note = "Looking in the App Store…"
            Task {
                do {
                    let apps = try await AppStore.find(w, for: device)
                    guard word == w else { return }
                    found = apps
                    note = apps.isEmpty ? "No app called “\(w)”." : nil
                } catch { note = "Couldn't reach the App Store." }
            }
        }
    }

    private func take(_ x: Extra) {
        if !extras.contains(where: { $0.id == x.id }) { extras.append(x); Extra.save(extras, device) }
        picked.insert(x.id)
        typed = ""; found = []; note = nil
    }

    private func forget(_ x: Extra) {
        extras.removeAll { $0.id == x.id }; picked.remove(x.id)
        Extra.save(extras, device)
    }

    private func make() {
        making = true
        model.lockScene = LockScene(kind: .locking, title: "Making the Lock…", inSheet: true)
        let mine = extras.filter { picked.contains($0.id) }
        model.run {
            defer {
                making = false
                model.lockScene = nil
            }
            model.phones[device] = try await model.call("phone-make", ["device": device.rawValue,
                                                              "apps": model.phones[device]?.apps.map(\.key).filter(picked.contains) ?? [],
                                                              "sites": mine.filter(\.site).map(\.id).joined(separator: " "),
                                                              "more": mine.filter { !$0.site }.map { ["id": $0.id, "name": $0.name] },
                                                              "seconds": minutes * 60,
                                                              "no_new_apps": noNewApps], as: PhoneStatus.self)
            dismiss()
            try? await Task.sleep(for: .milliseconds(400))  // one sheet closes before the next opens
            model.phoneInstalling = device
        }
    }
}

struct InstallPhoneLockSheet: View {
    let device: Handheld
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let lock = model.phones[device]?.first("waiting")
        let link = model.phones[device]?.link
        SheetForm(title: "Install It on the \(device.name)", primary: "It's Installed", primaryDisabled: lock == nil, action: {
            if let lock { model.phoneInstalled(device, lock) } else { dismiss() }
        }) {
            Section {
                if let link, let qr = Self.qr(link.url) {
                    VStack(spacing: 10) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 148, height: 148)
                            .padding(14).background { Color.white; Frame(radius: 10, width: 2, seed: 14).fill(Ink.lead) }
                            .accessibilityLabel("QR code for the \(device.name)")
                        if link.fetched {
                            Label("The \(device.name) has downloaded it", mark: .ok)
                        } else {
                            HStack(spacing: 4) {
                                Text("Works for")
                                Text(timerInterval: Date.now...max(Date.now, Date(timeIntervalSince1970: link.expires)), countsDown: true).monospacedDigit()
                            }
                            .foregroundStyle(Ink.soft)
                        }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Text("The code has expired. Close this, answer No, and make a new lock.").foregroundStyle(Ink.soft)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Scan the code with the \(device.name), on the same Wi-Fi.")
                    Text("2. In Safari, tap Download Lock, then Allow.")
                    Text("3. In Settings, tap Profile Downloaded, then Install.")
                }
            } footer: {
                Text("If the Mac asks about incoming connections, choose Allow.")
            }
        }
        .interactiveDismissDisabled()
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await model.refreshPhone(device)
            }
        }
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)), let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}

struct PhoneSetupSheet: View {
    let device: Handheld
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var supervised = false

    var body: some View {
        SheetForm(title: "Set Up Your \(device.name)", primary: "Done", action: {
            if supervised != (model.phones[device]?.ready ?? false) { model.phone(device, "phone-ready", ["on": supervised]) }
            dismiss()
        }) {
            Section {
                Text("App blocks only work on a “supervised” \(device.name), one that's managed by an organization. The organization is you. Turning that on erases the \(device.name) once.")
            }
            Section("Before You Erase") {
                step("Know your Apple Account password, and have a second way to get its codes (this Mac, or another phone number).")
                step("Move authenticator codes off the \(device.name), or turn on their sync. Without them you could lose accounts.")
                if device == .ipad {
                    step("In Files, move what's in “On My iPad” to iCloud Drive. Drawing and note apps may keep work only on the iPad: export it.")
                    step("If it has an eSIM, ask your carrier how to get it back.")
                } else {
                    step("Back up WhatsApp in its own settings. Telegram secret chats are lost.")
                    step("eSIM: ask your carrier how to get it back, or move it to another phone.")
                }
                step("If Screen Time has a code, have it at hand. Turning off Find My may ask for it.")
                step("Wait for Photos to finish uploading, then back up to iCloud and, encrypted, to this Mac.")
            }
            Section {
                step("Get Apple Configurator from the Mac App Store. Turn off Find My on the \(device.name).")
                step("Connect the \(device.name), choose Prepare, Manual Configuration, and tick Supervise Devices. Skip device management.")
                step("When it asks for an organization, skip signing in and make one with any name. Use the same one for your iPhone and iPad. Preparing then erases the \(device.name).")
                step("On the \(device.name), restore your backup, then turn Find My on again.")
                step("Look in Settings, General, About. It should say the \(device.name) is supervised.")
            } header: {
                Text("Set It Up")
            } footer: {
                Text("If it doesn't say so after restoring, prepare it again and set it up as new instead of from the backup.")
            }
            Section {
                Toggle("About Says My \(device.name) Is Supervised", isOn: $supervised)
            }
        }
        .onAppear { supervised = model.phones[device]?.ready ?? false }
    }

    private func step(_ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { MarkView(mark: .bullet, size: 16) }
    }
}
