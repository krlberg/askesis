// Askesis: the window. One calm page: how long is left, what to do next, the accounts, where it's saved.

import SwiftUI

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let f = model.fatal {
                ContentUnavailableView("Askesis can't start", systemImage: "exclamationmark.triangle", description: Text(f))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.unlocked {
                LockScreen()
            } else if model.status == nil {
                ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.main.exists {
                SetupView()
            } else if model.tab == "iphone" {
                PhoneView().toolbar { TabPicker() }
            } else {
                HomeView().toolbar { TabPicker() }
            }
        }
        .frame(minWidth: 520, minHeight: 480)
        .alert(model.errorTitle, isPresented: Binding(get: { model.showingError && !model.anySheetOpen },
                                                      set: { model.showingError = $0 })) {
            Button("OK") {}
        } message: {
            Text(model.errorText)
        }
        .sheet(item: $model.lockFlow) { LockSheet(flow: $0).environmentObject(model) }
        .sheet(item: Binding(get: { model.relockVault.map { RelockTarget(vault: $0) } },
                             set: { model.relockVault = $0?.vault })) { RelockSheet(vault: $0.vault).environmentObject(model) }
        .sheet(item: $model.sealTextFor) { SealTextSheet(target: $0).environmentObject(model) }
        .sheet(item: Binding(get: { model.savingNote.map { RelockTarget(vault: $0) } },
                             set: { model.savingNote = $0?.vault })) { SaveNoteSheet(account: $0.vault).environmentObject(model) }
        .sheet(isPresented: $model.addingMailbox) { AddMailboxSheet().environmentObject(model) }
        .sheet(isPresented: $model.addingAccount) { AddAccountSheet().environmentObject(model) }
        .sheet(item: $model.protecting) { ProtectSheet(renewing: $0.renewing).environmentObject(model) }
        .sheet(isPresented: $model.merging) { RecoverySheet(merging: true).environmentObject(model) }
        .sheet(isPresented: $model.recovering) { RecoverySheet().environmentObject(model) }
        .sheet(isPresented: $model.showingCopies) { CopiesSheet().environmentObject(model) }
        .sheet(item: Binding(get: { model.resealing.map { SealTarget(vault: "social", account: $0) } },
                             set: { model.resealing = $0?.account })) { ResealSheet(account: $0.account).environmentObject(model) }
        .sheet(item: Binding(get: { model.sealingSaved.map { SealTarget(vault: "social", account: $0) } },
                             set: { model.sealingSaved = $0?.account })) { SealSavedSheet(account: $0.account).environmentObject(model) }
        .alert("Start over?", isPresented: $model.askStartOver) {
            Button("Archive and Start Over", role: .destructive) { model.startOver() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every account comes off the list. Nothing is deleted: the sealed passwords move to an archive (and their copies are renamed \"older\"), and they still open on their dates. Saved, not sealed passwords stay where they are.")
        }

    }
}

/// The window's parts, in the middle of the toolbar.
struct TabPicker: ToolbarContent {
    @EnvironmentObject var model: AppModel
    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Section", selection: $model.tab) {
                Text("Passwords").tag("passwords")
                Text("iPhone").tag("iphone")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

struct RelockTarget: Identifiable { let vault: String; var id: String { vault } }

/// While a password is on the clipboard: a quiet countdown in the toolbar, and a button to clear it now.
struct ClipboardStatus: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let until = model.clipUntil, until > Date() {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard")
                Text(timerInterval: Date.now...until, countsDown: true).monospacedDigit()
                Button("Clear") { model.clearClipboard() }.controlSize(.small)
            }
            .foregroundStyle(.secondary)
            .help("The password is cleared from the clipboard when the timer ends")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Clipboard clears soon")
        }
    }
}

// MARK: - Home

/// One native grouped page, like System Settings: what askesis means, the email, the social accounts, where it's saved.
struct HomeView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let v = model.main
        let mail = v.mailboxKeys + (model.backup.accounts["tuta"] != nil && !v.mailboxKeys.contains("tuta") ? ["tuta"] : [])
        Form {
            Section { Definition() }
            Section("Email") {
                ForEach(mail, id: \.self) { key in AccountRow(key: key) }
            }
            Section {
                ForEach(v.socialKeys, id: \.self) { key in AccountRow(key: key) }
            } header: {
                Text("Social Media")
            } footer: {
                if !v.pendingRelock.isEmpty {
                    Text("Still to lock again with a new password: \(Words.list(v.pendingRelock.map { v.platform($0).label })).")
                }
            }
            Section { SavedLine() }
        }
        .formStyle(.grouped)
        .navigationTitle("Askesis")
        .toolbar {
            ToolbarItem(placement: .status) { ClipboardStatus() }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Add Mailbox…") { model.addingMailbox = true }
                    Button("Add Account…") { model.addingAccount = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help("Add a mailbox or an account")
            }
        }
    }
}

/// The pane header, like Screen Time or Focus: the icon, the name, and what it means.
struct Definition: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            Text("Askesis").font(.title2.bold())
            Text("From the Greek ἄσκησις, “exercise, training”. Self-discipline, built by holding back from what is quick and easy.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .help("askesis /ˈæs.kə.sɪs/, noun")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// One account: a Settings-style icon, its name, one action (or a quiet "Until Mon, Dec 21"), and a ⋯ menu.
struct AccountRow: View {
    @EnvironmentObject var model: AppModel
    let key: String

    var body: some View {
        let list = model.vaultName(for: key) == "backup" ? model.backup : model.main
        let info = list.accounts[key]
        let p = list.platform(key)
        HStack(spacing: 10) {
            PlatformTile(platform: p, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.label).lineLimit(1)
                if let sub = subtitle(info) {
                    Text(sub).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            RowAction(key: key)
            RowMenu(key: key)
        }
        .contextMenu { RowMenuItems(key: key) }
    }

    private func subtitle(_ info: AccountInfo?) -> String? {
        let login = info?.login ?? ""
        let base = login.isEmpty ? nil : login
        switch info?.state ?? .todo {
        case .saved: return [base, model.status?.protection.state == "none" ? "Saved, not protected yet" : (info?.note == true ? "Encrypted, with recovery" : "Encrypted, not sealed")].compactMap { $0 }.joined(separator: " · ")
        case .signedIn: return "Still signed in for the codes"
        case .check: return "Not confirmed yet"
        case .locked:
            if info?.method == "puzzle" {
                return info?.solving == true ? "Unlocking, \(Int((info?.puzzleProgress ?? 0) * 100))% done" : "Sealed by a puzzle"
            }
            return base
        case .todo: return base
        }
    }
}

struct RowAction: View {
    @EnvironmentObject var model: AppModel
    let key: String
    var big = false
    @State private var askUnlock = false

    var body: some View {
        let vname = model.vaultName(for: key)
        let list = vname == "backup" ? model.backup : model.main
        let info = list.accounts[key]
        let state = info?.state ?? .todo
        let mailbox = list.isMailbox(key) || key == "tuta"
        let own = info?.vault.flatMap { model.vault($0).exists ? $0 : nil } ?? (vname == "backup" ? "backup" : nil)
        let open = own.map { model.vault($0).isOpen(at: model.now) } ?? model.main.isOpen(at: model.now)
        Group {
            if open && (state == .locked || state == .check) {
                Button("Copy Password") { model.copyOpened(own ?? "social", key) }
                    .help("It's open. The password is never shown, only copied.")
            } else {
                switch state {
                case .locked:
                    if info?.method == "puzzle", let own {
                        if info?.solving == true {
                            if !big { PuzzleProgress(fraction: info?.puzzleProgress ?? 0) }
                            Button("Pause") { model.solve(own, pause: true) }
                        } else {
                            Button((info?.puzzleProgress ?? 0) > 0 ? "Resume Unlocking" : "Start Unlocking…") { askUnlock = true }
                                .confirmationDialog("Start unlocking?", isPresented: $askUnlock) {
                                    Button("Start Unlocking") { model.solve(own) }
                                } message: {
                                    Text("Your Mac starts working on the puzzle in the background. It takes about \(Int(info?.puzzleDays ?? 0)) days of computing; time asleep or switched off doesn't count. You can pause any time.")
                                }
                        }
                    } else if !big {
                        LockedUntil(date: info?.unlockDate ?? model.vault(vname).unlockDate)
                    }
                case .saved:
                    Button("Copy Password") { model.copySaved(key) }
                    if big { Button("Seal It…") { model.sealingSaved = key } }
                case .signedIn:
                    if big, info?.savedOnly == true { Button("Copy Password") { model.copySaved(key) } }
                    Button("Signed Out…") { model.startLock(key, finish: true) }
                case .check:
                    Button(mailbox ? "Try Again…" : "Redo…") { model.startLock(key, quick: mailbox) }
                case .todo:
                    Button("New Password…") { model.startLock(key) }
                }
            }
        }
        .controlSize(.small)
    }
}

/// The extras for an account, behind ⋯.
struct RowMenu: View {
    @EnvironmentObject var model: AppModel
    let key: String

    var body: some View {
        let vname = model.vaultName(for: key)
        let list = vname == "backup" ? model.backup : model.main
        let info = list.accounts[key]
        let state = info?.state ?? .todo
        let mailbox = list.isMailbox(key) || key == "tuta"
        let p = list.platform(key)
        let own = info?.vault.flatMap { model.vault($0).exists ? $0 : nil }
        let open = own.map { model.vault($0).isOpen(at: model.now) } ?? false
        let vaultName = own ?? (vname == "backup" ? "backup" : "social")
        let older = model.secrets(vaultName, key).filter { $0.kind == "password" }.dropFirst()
        Menu { RowMenu.items(model: model, key: key, vname: vname, list: list, info: info, state: state, mailbox: mailbox, p: p, own: own, open: open,
                     vaultName: vaultName, older: Array(older)) } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .imageScale(.large)
        .foregroundStyle(.secondary)
        .frame(width: 22)
        .help("More for \(p.label)")
    }

    @ViewBuilder static func items(model: AppModel, key: String, vname: String, list: VaultInfo, info: AccountInfo?, state: AccountInfo.State, mailbox: Bool,
                                    p: Platform, own: String?, open: Bool, vaultName: String, older: [OpenedSecret]) -> some View {
            if !older.isEmpty {
                Menu("Copy an Older Password") {
                    ForEach(Array(older.enumerated()), id: \.element.id) { i, sec in
                        Button(sec.confirmed == false ? "Older Password \(i + 1) (Not Confirmed)" : "Older Password \(i + 1)") {
                            model.copyOpened(vaultName, key, index: i + 1)
                        }
                    }
                }
                Divider()
            }
            if info?.savedOnly == true {
                Button("Seal It…") { model.sealingSaved = key }
                Button("Copy Password") { model.copySaved(key) }
                if (info?.plainOlder ?? 0) > 0 {
                    Menu("Copy an Older Password") {
                        ForEach(1...max(1, info?.plainOlder ?? 1), id: \.self) { i in
                            Button("Older Password \(i)") { model.copySaved(key, index: i) }
                        }
                    }
                }
                Divider()
            }
            if open, own != nil {
                Button("Lock Again…") { model.resealing = key }
            } else if state != .todo {
                Button(mailbox ? "New Password…" : "Lock Again with a New Password…") { model.startLock(key, quick: mailbox) }
            }
            if !mailbox {
                Menu("Uses Mailbox") {
                    ForEach(list.mailboxKeys, id: \.self) { m in
                        Toggle(isOn: Binding(get: { list.mailboxOf(key) == m },
                                             set: { on in if on { model.setMeta(key, ["mailbox": m],
                                                                                  done: "\(p.label) now uses \(list.mailboxText(m)).") } })) {
                            Text("\(list.platform(m).label)  \(list.accounts[m]?.login ?? "")")
                        }
                    }
                }
            }
            let note = mailbox ? "Recovery Phrase" : "2FA Backup Codes"
            if info?.note == true { Button("Copy \(note)") { model.copyNote(key) } }
            ForEach(open ? model.secrets(vaultName, key).filter { $0.kind != "password" } : []) { s in
                Button("Copy \(s.kind == "recovery" ? note : s.kind)") { model.copySecret(s.id) }
            }
            Button(info?.note == true ? "Replace \(note)…" : "Save \(note)…") { model.savingNote = key }
            if let login = info?.login, !login.isEmpty {
                Button("Copy Address") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(login, forType: .string)
                }
            }
            if info != nil && info?.note != true && (info?.passwords ?? 0) + (info?.other ?? 0) == 0 && info?.plain == nil {
                Divider()
                Button("Remove from List", role: .destructive) { model.removeAccount(key) }
            }
    }
}

/// The same items as the ⋯ menu, for right-click on a row (a view of its own, so it gets the app's data).
struct RowMenuItems: View {
    @EnvironmentObject var model: AppModel
    let key: String
    var body: some View {
        let vname = model.vaultName(for: key)
        let list = vname == "backup" ? model.backup : model.main
        let info = list.accounts[key]
        let own = info?.vault.flatMap { model.vault($0).exists ? $0 : nil }
        let vaultName = own ?? (vname == "backup" ? "backup" : "social")
        RowMenu.items(model: model, key: key, vname: vname, list: list, info: info, state: info?.state ?? .todo,
                                mailbox: list.isMailbox(key) || key == "tuta", p: list.platform(key), own: own,
                                open: own.map { model.vault($0).isOpen(at: model.now) } ?? false, vaultName: vaultName,
                                older: Array(model.secrets(vaultName, key).filter { $0.kind == "password" }.dropFirst()))
            .environmentObject(model)
    }
}

/// A puzzle-sealed account: how much of its puzzle this Mac has solved.
struct PuzzleProgress: View {
    let fraction: Double
    var big = false
    var body: some View {
        ProgressView(value: min(1, fraction))
            .progressViewStyle(.circular)
            .controlSize(.small)
            .help("Unlocking: \(Int(fraction * 100))% of the puzzle solved")
    }
}

/// A quiet "🔒 Mon, Dec 21" for a locked account.
struct LockedUntil: View {
    let date: Date
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "lock.fill").imageScale(.small)
            Text(Words.shortDate(date))
        }
        .foregroundStyle(.secondary)
        .help("Locked until \(Words.when(date, year: true))")
        .accessibilityLabel("Locked until \(Words.when(date, year: true))")
    }
}

// MARK: - Where it's saved

struct SavedLine: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let all = model.main.copies + model.backup.copies + model.ownVaults.flatMap { model.vault($0.name).copies }
        let good = all.allSatisfy(\.isGood)
        let places = ["This Mac"] + (NSOrderedSet(array: all.map(\.place)).array as? [String] ?? [])
        LabeledContent {
            Button("Details…") { model.showingCopies = true }.controlSize(.small)
        } label: {
            HStack(spacing: 10) {
                PlatformTile(platform: Platform.of("icloud"), size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Backups")
                    Label(good ? Words.list(places) : "A copy needs attention",
                          systemImage: good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct CopiesSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var folders: [String] = []
    @State private var connected: [String] = []

    private func change(_ body: [String: Any]) {
        model.run {
            let r = try await self.model.call("backup-folders", body, as: BackupFolders.self)
            self.folders = r.folders
            self.connected = r.connected
            if body["add"] != nil {
                await self.model.refresh(quiet: true)
                self.model.show("Everything is copied there now.")
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Back Up Here"
        panel.message = "Choose a folder on a USB drive, an external drive, or in Dropbox or Google Drive."
        if panel.runModal() == .OK, let url = panel.url { change(["add": url.path]) }
    }

    var body: some View {
        SheetForm(title: "Backups", primary: "Done", action: { dismiss() }, showsCancel: false) {
            Section {
                ForEach(rows, id: \.0) { label, ok, detail in
                    LabeledContent {
                        Text(detail).foregroundStyle(.secondary)
                    } label: {
                        Label(label, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                    }
                }
            } footer: {
                Text("Every vault is copied, sealed the same way. If this Mac is lost, the copy in iCloud Drive still opens on its date.")
            }
            Section {
                ForEach(folders, id: \.self) { f in
                    LabeledContent {
                        HStack {
                            Text(connected.contains(f) ? "Up to Date" : "Not Connected").foregroundStyle(.secondary)
                            Button { change(["remove": f]) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help("Stop copying here. Nothing there is deleted.")
                        }
                    } label: {
                        Label((f as NSString).abbreviatingWithTildeInPath, systemImage: "externaldrive")
                    }
                }
                Button("Add Folder…") { pickFolder() }
            } header: {
                Text("Extra Backup Folders")
            } footer: {
                Text("A USB drive, an external drive, Dropbox or Google Drive. Everything is copied there too.")
            }
            Section {
                let p = model.status?.protection ?? Protection()
                if p.state == "none" {
                    Button("Protect Saved Passwords…") { dismiss(); DispatchQueue.main.async { model.protecting = ProtectTarget(renewing: false) } }
                } else {
                    LabeledContent("Encryption", value: "On")
                    ForEach(model.passwordPlaces) { place in
                        LabeledContent {
                            Text(place.words).foregroundStyle(.secondary)
                        } label: {
                            Label(place.name, systemImage: place.complete ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor)
                        }
                    }
                    if p.readableLeft > 0 {
                        Label("\(p.readableLeft) readable password \(p.readableLeft == 1 ? "file is" : "files are") still in the Askesis folders", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    ForEach(p.unchecked, id: \.self) { u in
                        Label("Askesis isn't allowed to look in \(copyPlace(u))", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    if p.otherVaults > 0 {
                        Button("Add Passwords From Another Setup…") { dismiss(); DispatchQueue.main.async { model.merging = true } }
                    }
                    Button("New Recovery Key…") { dismiss(); DispatchQueue.main.async { model.protecting = ProtectTarget(renewing: true) } }
                }
            } header: {
                Text("Saved Passwords")
            }
            Section {
                Button("Check Again") { model.sync() }.disabled(model.busy)
            }
        }
        .onAppear { change([:]); Task { await model.checkPasswords() } }
    }

    /// One line per place: "iCloud Drive", "Documents", or a backup folder, with whether every vault is up to date there.
    private var rows: [(String, Bool, String)] {
        let all = model.main.copies + model.backup.copies + model.ownVaults.flatMap { model.vault($0.name).copies }
        var out: [String: (Bool, String)] = [:]
        for c in all {
            let prev = out[c.place]
            let ok = (prev?.0 ?? true) && c.isGood
            out[c.place] = (ok, ok ? (c.icloud.map { $0 == "uploaded" ? "Up to Date, Uploaded" : "Up to Date, \($0.capitalized)" } ?? "Up to Date") : c.state)
        }
        return out.keys.sorted().map { ($0, out[$0]!.0, out[$0]!.1) }
    }
}

// MARK: - Picking a date

/// Until when: a "Seal For" menu of common lengths, and the exact day and time (09:00 by default).
struct DurationPicker: View {
    @Binding var date: Date
    var minimum: Date? = nil
    var start = 7  // 0: keep the date it was given
    @State private var preset = 0

    private let presets: [(Int, String)] = [(1, "1 Day"), (3, "3 Days"), (7, "1 Week"), (14, "2 Weeks"), (30, "1 Month"),
                                            (90, "3 Months"), (180, "6 Months")]
    private var cal: Calendar { Calendar.current }
    private var lowest: Date { max(minimum ?? .distantPast, Date().addingTimeInterval(120)) }

    var body: some View {
        Picker("Seal For", selection: $preset) {
            ForEach(presets, id: \.0) { Text($0.1).tag($0.0) }
            Divider()
            Text("Custom").tag(0)
        }
        .onChange(of: preset) { _, d in if d > 0 { set(days: d) } }
        DatePicker("Opens", selection: Binding(get: { date }, set: { date = max($0, lowest); syncPreset() }),
                   in: lowest..., displayedComponents: [.date, .hourAndMinute])
            .onAppear {
                if start > 0 { preset = start; set(days: start) } else { if date < lowest { date = lowest }; syncPreset() }
            }
    }

    private func presetDate(_ d: Int) -> Date {
        let base = cal.date(byAdding: .day, value: d, to: cal.startOfDay(for: Date())) ?? date
        return max(cal.date(bySettingHour: 9, minute: 0, second: 0, of: base) ?? base, lowest)
    }

    private func set(days d: Int) { date = presetDate(d) }

    private func syncPreset() {
        preset = presets.first { presetDate($0.0) == date }?.0 ?? 0
    }
}

// MARK: - First run

struct SetupView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ContentUnavailableView {
            Label { Text("Welcome to Askesis") } icon: {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            }
        } description: {
            Text("Give each account a new password you never see. Seal it until a date, or keep it hidden and copy it when you need it. Nothing changes on your accounts until you make a password for one.")
        } actions: {
            Button("Get Started") { model.createVault("social", until: Date().addingTimeInterval(86400)) }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.busy)
                .keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - Sheets

/// The shared shape of every sheet: a grouped form with a title row, then Cancel and the default button.
struct SheetForm<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var model: AppModel
    let title: String
    var platform: Platform? = nil
    let primary: String
    var primaryDisabled = false
    let action: () -> Void
    var showsCancel = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: title, platform: platform)
            Form { content }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                if showsCancel { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                Button(primary, action: action).keyboardShortcut(.defaultAction).disabled(primaryDisabled)
            }
            .controlSize(.large)
            .padding(20)
        }
        .modifier(SheetSize())
        .alert(model.errorTitle, isPresented: $model.showingError) { Button("OK") {} } message: { Text(model.errorText) }
    }
}

/// A sheet's title, centered above its form, with the account's icon.
struct SheetHeader: View {
    let title: String
    var platform: Platform? = nil
    var body: some View {
        VStack(spacing: 6) {
            if let platform { PlatformTile(platform: platform, size: 40) }
            Text(title).font(.headline).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
    }
}

/// Every sheet is the same width; on macOS 15 and later its height fits the form.
struct SheetSize: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.frame(width: 500).presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            content.frame(width: 500).frame(minHeight: 300, idealHeight: 480)
        }
    }
}

struct RelockSheet: View {
    @EnvironmentObject var model: AppModel
    let vault: String
    @State private var date = Date()

    var body: some View {
        SheetForm(title: "Lock Again", primary: "Lock Again", primaryDisabled: model.busy,
                  action: { model.relock(vault, until: date) }) {
            Section {
                DurationPicker(date: $date)
            } footer: {
                Text("This makes a new vault with a new date. Then you lock each account again with a new password. The old vault is kept.")
            }
        }
    }
}

/// A recovery phrase or 2FA backup codes: from the clipboard straight into an encrypted file, never shown.
struct SaveNoteSheet: View {
    @EnvironmentObject var model: AppModel
    let account: String
    var body: some View {
        let list = model.vaultName(for: account) == "backup" ? model.backup : model.main
        let p = list.platform(account)
        let mailbox = list.isMailbox(account) || account == "tuta"
        SheetForm(title: "Save \(p.label) \(mailbox ? "Recovery Phrase" : "2FA Backup Codes")", platform: p,
                  primary: "Save from Clipboard", primaryDisabled: model.busy, action: { model.saveNote(account) }) {
            Section {
                Text(mailbox ? "1. Open the original and copy only the words." : "1. Copy the codes.")
                Text("2. Come back and choose Save from Clipboard.")
                Text("3. To check it, choose Copy in the ⋯ menu, paste it somewhere and compare. Then delete the original.")
            } footer: {
                Text("It's encrypted like your passwords. When \(p.label) is sealed, this is sealed with it, because it can reset the password.")
            }
        }
    }
}

struct SealTextSheet: View {
    @EnvironmentObject var model: AppModel
    let target: SealTarget
    @State private var label = ""

    var body: some View {
        let p = model.main.platform(target.account)
        SheetForm(title: "Seal Text for \(p.label)", platform: p, primary: "Seal Clipboard Text", primaryDisabled: model.busy,
                  action: {
                      model.sealClipboard(vault: target.vault, account: target.account,
                                          label: label.trimmingCharacters(in: .whitespaces).isEmpty ? "recovery-code" : label)
                  }) {
            Section {
                TextField("What Is It?", text: $label, prompt: Text("Recovery code"))
            } footer: {
                Text("Copy the text first, such as a recovery code or 2FA backup codes. Askesis seals what's on the clipboard, then clears it. Afterwards, delete any other copy.")
            }
        }
    }
}

struct AddMailboxSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var provider = "proton"
    @State private var address = ""
    @State private var users: Set<String> = []

    var body: some View {
        let v = model.main
        SheetForm(title: "Add a Mailbox", primary: "Add Mailbox", primaryDisabled: model.busy || !address.contains("@"),
                  action: { model.addMailbox(provider: provider, address: address.trimmingCharacters(in: .whitespaces), users: Array(users)) }) {
            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(Platform.mailProviders, id: \.self) { key in
                        Text(key == "mail" ? "Other" : Platform.of(key).label).tag(key)
                    }
                }
                TextField("Address", text: $address, prompt: Text("name@example.com"))
            }
            Section {
                ForEach(v.socialKeys, id: \.self) { key in
                    Toggle(v.platform(key).label, isOn: Binding(get: { users.contains(key) },
                                                                 set: { if $0 { users.insert(key) } else { users.remove(key) } }))
                }
            } header: {
                Text("Used By")
            }
        }
    }
}

struct AddAccountSheet: View {
    @EnvironmentObject var model: AppModel
    @State private var name = ""
    @State private var login = ""

    var body: some View {
        let taken = Set(model.main.socialKeys)
        SheetForm(title: "Add an Account", primary: "Add Account", primaryDisabled: model.busy || Platform.keyFor(name).isEmpty,
                  action: {
                      model.addAccount(name: name.trimmingCharacters(in: .whitespaces), login: login.trimmingCharacters(in: .whitespaces),
                                       mailbox: model.main.mailboxKeys.first ?? "")
                  }) {
            Section {
                HStack {
                    TextField("Name", text: $name, prompt: Text("Snapchat"))
                    Menu("Suggestions") {
                        ForEach(Platform.suggestions.filter { !taken.contains(Platform.keyFor($0)) }, id: \.self) { s in
                            Button(s) { name = s }
                        }
                    }
                    .fixedSize()
                }
                TextField("Username or Email", text: $login, prompt: Text("Optional"))
            } footer: {
                Text("It's added to the list. Make its new password whenever you're ready.")
            }
        }
    }
}

/// Seal a password that was only saved: it moves into a vault, and the plain copies are deleted.
struct SealSavedSheet: View {
    @EnvironmentObject var model: AppModel
    let account: String
    @State private var choice = SealChoice()
    @State private var ask = false

    var body: some View {
        let p = model.main.platform(account)
        SheetForm(title: "Seal \(p.label)'s Password", platform: p, primary: "Seal…", primaryDisabled: model.busy,
                  action: { ask = true }) {
            SealOptions(choice: $choice, allowUnsealed: false)
            Section {} footer: {
                Text("The password it uses now is sealed, then the saved copies on this Mac, in Documents and in iCloud Drive are deleted. Nothing changes on \(p.label).")
            }
        }
        .confirmationDialog("Seal this password?", isPresented: $ask) {
            Button("Seal") { model.sealSaved(account, choice) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(choice.method == "puzzle" ? "It opens after about \(Int(choice.puzzleDays)) days of computing, once you start unlocking."
                                            : "You can't open it before \(Words.when(choice.date, year: true)).")
        }
        .onAppear {
            let main = model.main.unlockDate
            choice.date = main > Date().addingTimeInterval(3600) ? main : Date().addingTimeInterval(7 * 86400)
            choice.puzzleDays = max(60, choice.dateDays * 2)
        }
    }
}

/// Lock an open account again: the same password by default (nothing changes on the site), or a new one.
struct ResealSheet: View {
    @EnvironmentObject var model: AppModel
    let account: String
    @State private var choice = SealChoice()
    @State private var newPassword = false
    @State private var ask = false

    var body: some View {
        let p = model.main.platform(account)
        SheetForm(title: "Lock \(p.label) Again", platform: p, primary: newPassword ? "Continue…" : "Lock Again…",
                  primaryDisabled: model.busy,
                  action: {
                      if newPassword {
                          model.resealing = nil
                          let c = choice
                          DispatchQueue.main.async { model.startLock(account, relockWith: c) }
                      } else {
                          ask = true
                      }
                  }) {
            Section {
                Toggle(isOn: $newPassword) {
                    Text("Make a New Password")
                    Text(newPassword ? "You'll paste a new one on \(p.label). The current one is kept too."
                                     : "Keeps the same password, so nothing changes on \(p.label).")
                }
            }
            SealOptions(choice: $choice, allowUnsealed: false)
        }
        .confirmationDialog("Lock it again?", isPresented: $ask) {
            Button("Lock Again") { model.reseal(account, choice) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(choice.method == "puzzle" ? "It opens after about \(Int(choice.puzzleDays)) days of computing, once you start unlocking."
                                            : "You can't open it before \(Words.when(choice.date, year: true)).")
        }
        .onAppear {
            let info = model.main.accounts[account]
            choice.method = info?.method ?? "both"
            choice.date = Date().addingTimeInterval(7 * 86400)
            choice.puzzleDays = max(info?.puzzleDays ?? 60, choice.dateDays)
        }
    }
}

/// Askesis opens locked: Touch ID (or the Mac's password) first, like the Passwords app.
struct LockScreen: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ContentUnavailableView {
            Label("Askesis Is Locked", systemImage: "lock.fill")
        } description: {
            Text(model.authFailed ? "Not unlocked. Try again, or use your Mac's password." : "Unlock with Touch ID or your Mac's password.")
        } actions: {
            Button("Unlock") { model.authenticate() }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
            if model.status?.protection.state == "locked" { Button("Use Recovery Key…") { model.recovering = true }.buttonStyle(.link) }
        }
    }
}
