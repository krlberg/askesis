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
                            Text(s.first("ended") == nil ? "Start with a 15-minute test, to see it lock and unlock by itself." : "")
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
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Askesis")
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
        VStack(spacing: 8) {
            Image(systemName: "iphone").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
            Text("iPhone").font(.title2.bold())
            Text("Lock apps and websites on your iPhone until a time you choose. It unlocks by itself.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var setup: some View {
        Section {
            LabeledContent {
                Button("Show Steps…") { showingSteps = true }
            } label: {
                Text("Set Up Your iPhone")
                Text("Needed once. It erases the iPhone, so back it up first.")
            }
        } footer: {
            Text("Without this, iOS ignores the app block, and your own passcode could remove it at any time.")
        }
    }

    private func active(_ lock: PhoneStatus.Lock) -> some View {
        Section("Locked Now") {
            LabeledContent {
                Text("\(Words.left(lock.end.timeIntervalSince(model.now))) left").foregroundStyle(.secondary).monospacedDigit()
            } label: {
                Label(lock.label, systemImage: "lock.fill")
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
                Text("If the iPhone didn't unlock by itself, Still Locked? shows the password that removes the lock.")
            }
        }
    }
}

struct NewPhoneLockSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var picked: Set<String> = []
    @State private var sites = ""
    @State private var minutes = 15
    @State private var noNewApps = false
    @State private var asking = false
    @State private var making = false

    static let lengths: [(Int, String)] = [(15, "15 Minutes"), (60, "1 Hour"), (180, "3 Hours"), (480, "8 Hours"), (1440, "1 Day"),
                                           (4320, "3 Days"), (10080, "1 Week"), (20160, "2 Weeks"), (43200, "30 Days")]

    var body: some View {
        SheetForm(title: "New iPhone Lock", primary: making ? "Preparing…" : "Continue",
                  primaryDisabled: making || (picked.isEmpty && sites.trimmingCharacters(in: .whitespaces).isEmpty),
                  action: { asking = true }) {
            Section("Apps and Their Websites") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 10) {
                    ForEach(model.phone?.apps ?? []) { app in
                        Toggle(app.label, isOn: Binding(get: { picked.contains(app.key) },
                                                        set: { if $0 { picked.insert(app.key) } else { picked.remove(app.key) } }))
                            .toggleStyle(.checkbox)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                TextField("Other Websites", text: $sites, prompt: Text("example.com, another.com"))
                Toggle(isOn: $noNewApps) {
                    Text("Hide the App Store")
                    Text("No new apps can be installed while it's locked.")
                }
                Picker("Lock For", selection: $minutes) {
                    ForEach(Self.lengths, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
        }
        .confirmationDialog("Lock for \(Self.lengths.first { $0.0 == minutes }?.1.lowercased() ?? "")?", isPresented: $asking) {
            Button("Make the Lock") { make() }
        } message: {
            Text("Once it's installed on the iPhone, you can't end it early.")
        }
    }

    private func make() {
        making = true
        model.run {
            defer { making = false }
            model.phone = try await model.call("phone-make", ["apps": Array(picked), "sites": sites, "seconds": minutes * 60,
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
                            .padding(8).background(.white, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityLabel("QR code for the iPhone")
                        if link.fetched {
                            Label("The iPhone has downloaded it", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
                        } else {
                            HStack(spacing: 4) {
                                Text("Works for")
                                Text(timerInterval: Date.now...max(Date.now, Date(timeIntervalSince1970: link.expires)), countsDown: true).monospacedDigit()
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Text("The code has expired. Close this, answer No, and make a new lock.").foregroundStyle(.secondary)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Scan the code with the iPhone, on the same Wi-Fi.")
                    Text("2. In Safari, tap Download Lock, then Allow.")
                    Text("3. In Settings, tap Profile Downloaded, then Install.")
                }
            } footer: {
                Text("If the Mac asks whether to accept incoming connections, choose Allow. The link closes when you're done.")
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
                Text("iOS only obeys app blocks on a “supervised” iPhone. Switching that on erases the phone once; you then restore your backup.")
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
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.secondary) }
    }
}
