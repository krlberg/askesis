// Askesis: the iPhone tab. Makes a lock (a configuration profile), hands it to the iPhone with a QR code, and shows
// what's locked until when. The iPhone enforces it and removes it by itself.

import CoreImage.CIFilterBuiltins
import SwiftUI

struct PhoneStatus: Decodable {
    struct App: Decodable, Identifiable { var key: String; var label: String; var id: String { key } }
    struct Lock: Decodable, Identifiable {
        var id: String; var label: String; var until: Double; var state: String
        var end: Date { Date(timeIntervalSince1970: until) }
    }
    struct Link: Decodable { var id: String; var url: String; var expires: Double; var fetched: Bool }
    var ready: Bool
    var link: Link?
    var locks: [Lock]
    var apps: [App]
    func first(_ state: String) -> Lock? { locks.first { $0.state == state } }
}

private struct PhonePassword: Decodable { var password: String }

extension AppModel {
    func phone(_ path: String, _ body: [String: Any] = [:]) {
        run { self.phone = try await self.call(path, body, as: PhoneStatus.self) }
    }

    func refreshPhone() async {
        if let s = try? await call("phone", as: PhoneStatus.self) { phone = s }
    }

    func phonePassword(_ id: String) {
        run { self.phonePasswordText = try await self.call("phone-password", ["id": id], as: PhonePassword.self).password }
    }
}

struct PhoneView: View {
    @EnvironmentObject var model: AppModel
    @State private var showingSteps = false

    var body: some View {
        Form {
            if let s = model.phone {
                Section { header }
                if !s.ready {
                    setup
                } else {
                    if let lock = s.first("on") { active(lock) }
                    if let lock = s.first("waiting"), !model.phoneInstalling { unanswered(lock) }
                    if s.first("on") == nil && s.first("waiting") == nil {
                        Section {
                            Button("New iPhone Lock…") { model.phoneMaking = true }
                        } footer: {
                            Text(s.first("ended") == nil ? "Start with a 15-minute test." : "")
                        }
                    }
                    ended(s.locks.filter { $0.state == "ended" })
                    Section {
                        LabeledContent("iPhone") {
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
                await model.refreshPhone()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .sheet(isPresented: $showingSteps) { PhoneSetupSheet().environmentObject(model) }
        .sheet(isPresented: $model.phoneMaking) { NewPhoneLockSheet().environmentObject(model) }
        .sheet(isPresented: $model.phoneInstalling) { InstallPhoneLockSheet().environmentObject(model) }
        .alert("Removal Password", isPresented: Binding(get: { model.phonePasswordText != nil },
                                                        set: { if !$0 { model.phonePasswordText = nil } })) {
            Button("Done") {}
        } message: {
            Text("\(model.phonePasswordText ?? "")\n\nOn the iPhone: Settings, General, VPN & Device Management, Askesis lock, Remove Profile.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 18) {
            MarkView(mark: .phone, size: 118, colour: 0x5AA9D6).frame(width: 120)
            VStack(alignment: .leading, spacing: 6) {
                Text("iPhone").font(.hand(42))
                Text("Lock apps and websites until a time you choose.")
                    .font(.text(14.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var setup: some View {
        Section {
            LabeledContent {
                Button("Show Steps…") { showingSteps = true }
            } label: {
                Text("Set Up Your iPhone")
                Text("Once. It erases the iPhone, so back it up first.")
            }
        } footer: {
            Text("Without this, iOS ignores app blocks.")
        }
    }

    private func active(_ lock: PhoneStatus.Lock) -> some View {
        Section("Locked Now") {
            LabeledContent {
                Text("\(Words.left(lock.end.timeIntervalSince(model.now))) left").foregroundStyle(Ink.soft).monospacedDigit()
            } label: {
                Text(lock.label)
                Text("Until \(Words.when(lock.end))")
            }
        }
    }

    private func unanswered(_ lock: PhoneStatus.Lock) -> some View {
        Section {
            LabeledContent {
                HStack {
                    Button("No") { model.phone("phone-discard", ["id": lock.id]) }
                    Button("Yes") { model.phone("phone-confirm", ["id": lock.id]) }
                }
            } label: {
                Text("Did you install this lock?")
                Text(lock.label)
            }
        } footer: {
            Text("Check on the iPhone: Settings, General, VPN & Device Management.")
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

    static var saved: [Extra] {
        get { UserDefaults.standard.data(forKey: "phoneExtras").flatMap { try? JSONDecoder().decode([Extra].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "phoneExtras") }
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

    static func find(_ name: String) async throws -> [Found] {
        var u = URLComponents(string: "https://itunes.apple.com/search")!
        u.queryItems = [.init(name: "term", value: name), .init(name: "entity", value: "software"), .init(name: "limit", value: "4"),
                        .init(name: "country", value: Locale.current.region?.identifier ?? "US")]
        let (data, _) = try await URLSession(configuration: .ephemeral).data(from: u.url!)
        return try JSONDecoder().decode(Reply.self, from: data).results
    }
}

struct NewPhoneLockSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var picked: Set<String> = []
    @State private var extras = Extra.saved
    @State private var typed = ""
    @State private var found: [AppStore.Found] = []
    @State private var note: String?  // what the search says
    @State private var minutes = 15
    @State private var noNewApps = false
    @State private var asking = false
    @State private var making = false

    static let lengths: [(Int, String)] = [(15, "15 Minutes"), (60, "1 Hour"), (180, "3 Hours"), (480, "8 Hours"), (1440, "1 Day"),
                                           (4320, "3 Days"), (10080, "1 Week"), (20160, "2 Weeks"), (43200, "30 Days")]

    var body: some View {
        SheetForm(title: "New iPhone Lock", primary: making ? "Preparing…" : "Continue",
                  primaryDisabled: making || (picked.isEmpty && word.isEmpty),
                  action: { if word.isEmpty { asking = true } else { add() } }) {
            Section("Apps and Websites") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(model.phone?.apps ?? []) { app in
                        Toggle(app.label, isOn: Binding(get: { picked.contains(app.key) },
                                                        set: { if $0 { picked.insert(app.key) } else { picked.remove(app.key) } }))
                    }
                    ForEach(extras) { x in
                        Toggle(isOn: Binding(get: { picked.contains(x.id) },
                                             set: { if $0 { picked.insert(x.id) } else { picked.remove(x.id) } })) {
                            Text(x.name).lineLimit(1).truncationMode(.middle)
                        }
                            .contextMenu { Button("Remove From List") { forget(x) } }
                            .help(x.site ? "Website" : "App only. Add its website too if it has one.")
                    }
                }
                .padding(.vertical, 4)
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
                PencilPicker(title: "Lock For", selection: $minutes, options: Self.lengths)
            }
        }
        .confirmationDialog("Lock for \(Self.lengths.first { $0.0 == minutes }?.1.lowercased() ?? "")?", isPresented: $asking) {
            Button("Make the Lock") { make() }
        } message: {
            Text("Once it's installed on the iPhone, you can't end it early.")
        }
    }

    private var word: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A website goes straight on the list; an app is looked up first.
    private func add() {
        let w = word
        guard !w.isEmpty else { return }
        found = []; note = nil
        if let known = model.phone?.apps.first(where: { $0.label.lowercased() == w.lowercased() }) {
            picked.insert(known.key); typed = ""
        } else if w.contains("."), !w.contains(" ") {
            guard let site = Extra.website(w) else { note = "That isn't a website address."; return }
            take(site)
        } else {
            note = "Looking in the App Store…"
            Task {
                do {
                    let apps = try await AppStore.find(w)
                    guard word == w else { return }
                    found = apps
                    note = apps.isEmpty ? "No app called “\(w)”." : nil
                } catch { note = "Couldn't reach the App Store." }
            }
        }
    }

    private func take(_ x: Extra) {
        if !extras.contains(where: { $0.id == x.id }) { extras.append(x); Extra.saved = extras }
        picked.insert(x.id)
        typed = ""; found = []; note = nil
    }

    private func forget(_ x: Extra) {
        extras.removeAll { $0.id == x.id }; picked.remove(x.id)
        Extra.saved = extras
    }

    private func make() {
        making = true
        let mine = extras.filter { picked.contains($0.id) }
        model.run {
            defer { making = false }
            model.phone = try await model.call("phone-make", ["apps": model.phone?.apps.map(\.key).filter(picked.contains) ?? [],
                                                              "sites": mine.filter(\.site).map(\.id).joined(separator: " "),
                                                              "more": mine.filter { !$0.site }.map { ["id": $0.id, "name": $0.name] },
                                                              "seconds": minutes * 60,
                                                              "no_new_apps": noNewApps], as: PhoneStatus.self)
            dismiss()
            try? await Task.sleep(for: .milliseconds(400))  // one sheet closes before the next opens
            model.phoneInstalling = true
        }
    }
}

struct InstallPhoneLockSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let lock = model.phone?.first("waiting")
        let link = model.phone?.link
        SheetForm(title: "Install It on the iPhone", primary: "It's Installed", primaryDisabled: lock == nil, action: {
            if let lock { model.phone("phone-confirm", ["id": lock.id]) }
            dismiss()
        }) {
            Section {
                if let link, let qr = Self.qr(link.url) {
                    VStack(spacing: 10) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 148, height: 148)
                            .padding(14).background { Color.white; Frame(radius: 10, width: 2, seed: 14).fill(Ink.lead) }
                            .accessibilityLabel("QR code for the iPhone")
                        if link.fetched {
                            Label("The iPhone has downloaded it", mark: .ok)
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
                    Text("1. Scan the code with the iPhone, on the same Wi-Fi.")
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
                await model.refreshPhone()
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
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var supervised = false

    var body: some View {
        SheetForm(title: "Set Up Your iPhone", primary: "Done", action: {
            if supervised != (model.phone?.ready ?? false) { model.phone("phone-ready", ["on": supervised]) }
            dismiss()
        }) {
            Section {
                Text("iOS only obeys app blocks on a “supervised” iPhone. Turning that on erases the phone once.")
            }
            Section("Before You Erase") {
                step("Know your Apple Account password, and have a second way to get its codes (this Mac, or another phone number).")
                step("Move authenticator codes off the phone, or turn on their sync. Without them you could lose accounts.")
                step("Back up WhatsApp in its own settings. Telegram secret chats are lost.")
                step("eSIM: ask your carrier how to get it back, or move it to another phone.")
                step("Wait for Photos to finish uploading, then back up to iCloud and, encrypted, to this Mac.")
            }
            Section {
                step("Get Apple Configurator from the Mac App Store. Turn off Find My on the iPhone.")
                step("Connect the iPhone, choose Prepare, Manual Configuration, and tick Supervise Devices. Skip device management. This erases it.")
                step("On the iPhone, restore your backup, then turn Find My on again.")
                step("Look in Settings, General, About. It should say the iPhone is supervised.")
            } header: {
                Text("Set It Up")
            } footer: {
                Text("If it doesn't say so after restoring, prepare it again and set it up as new instead of from the backup.")
            }
            Section {
                Toggle("About Says My iPhone Is Supervised", isOn: $supervised)
            }
        }
        .onAppear { supervised = model.phone?.ready ?? false }
    }

    private func step(_ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { MarkView(mark: .bullet, size: 16) }
    }
}
