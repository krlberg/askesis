// Askesis: the window. One calm page: how long is left, what to do next, the accounts, where it's saved.

import LocalAuthenticationEmbeddedUI
import SwiftUI

// MARK: - Root

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if let f = model.fatal {
                Poster(title: "Askesis can't start", text: f) { MarkView(mark: .warning, size: 64) } actions: {}
            } else if !model.unlocked {
                LockScreen()
            } else if model.status == nil {
                PencilWait().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.main.exists {
                SetupView()
            } else {
                VStack(spacing: 0) {
                    TopBar()
                    TabContentView(tab: model.tab)
                        .id(model.tab)
                    ClipboardStatus()
                }
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .navigationTitle("Askesis")
        .modifier(Page())
        .frame(minWidth: 520, minHeight: 480)
        .lockCurtain()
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
        .sheet(isPresented: $model.addingAccount) { WebsiteSheet().environmentObject(model) }
        .sheet(item: Binding(get: { model.editingAccount.map { RelockTarget(vault: $0) } },
                             set: { model.editingAccount = $0?.vault })) { WebsiteSheet(editing: $0.vault).environmentObject(model) }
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
            Text("The list starts empty. Nothing is deleted: sealed passwords move to an archive and still open on their dates.")
        }

    }
}

/// The window's paper, and what it knows: the tab you're on, how far the next lock is, and the drafting grid.
private struct Page: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content
            .onPaper(folded: true)
            .environment(\.paperTab, model.tab)  // after the paper: it reads these too
            .environment(\.lockProgress, model.lockProgress)
            .environment(\.draftingMode, model.draftingMode)
    }
}

/// Renders the active tab with a gentle fade-in on appearance (zero scrollview overlap glitches).
private struct TabContentView: View {
    let tab: String
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown = false

    var body: some View {
        Group {
            switch tab {
            case "iphone": PhoneView(device: .iphone)
            case "ipad": PhoneView(device: .ipad)
            case "mac": MacView()
            default: HomeView()
            }
        }
        .opacity(still || shown ? 1 : 0)
        .onAppear {
            guard !still else { shown = true; return }
            withAnimation(.easeOut(duration: 0.16)) { shown = true }
        }
    }
}

/// The top of the page: the parts of the app, the one you're on highlighted.
struct TopBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        HStack(spacing: 26) {
            Spacer()
            tab("Passwords", "passwords")
            tab("Mac", "mac")
            tab("iPhone", "iphone")
            tab("iPad", "ipad")
            Spacer()
        }
        .frame(height: 54)
    }

    private var passwords: Bool { !["mac", "iphone", "ipad"].contains(model.tab) }

    private func tab(_ title: String, _ key: String) -> some View {
        let on = model.tab == key || (key == "passwords" && passwords)
        return Button { model.selectTab(key) } label: {
            Text(title).font(.hand(19)).foregroundStyle(on ? Ink.dark : Ink.soft)
                .highlighted(on, seed: key.seed)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

struct RelockTarget: Identifiable { let vault: String; var id: String { vault } }

/// While a password is on the clipboard: a note at the bottom of the page, and a button to clear it now.
struct ClipboardStatus: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        if let until = model.clipUntil, until > Date() {
            VStack(spacing: 8) {
                Rule(width: 1.4, seed: 40).fill(Ink.lead).frame(height: 4)
                HStack(spacing: 9) {
                    MarkView(mark: .clipboard, size: 18)
                    Text("Copied. The clipboard clears in")
                    Text(timerInterval: Date.now...until, countsDown: true).monospacedDigit().highlighted(seed: 31)
                    Spacer()
                    Button("Clear Now") { model.clearClipboard() }.controlSize(.small)
                }
            }
            .padding(.horizontal, 30).padding(.bottom, 14)
            .accessibilityElement(children: .combine)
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
        let waiting = v.pendingRelock.filter { v.accounts[$0]?.hidden != true }
        Form {
            Section { TabHeader(title: "Askesis", text: "From the Greek ἄσκησις, “training”: holding back from what is quick and easy.") }
            Section("Email") {
                ForEach(mail, id: \.self) { key in AccountRow(key: key) }
                AddLine(title: "Add a Mailbox…") { model.addingMailbox = true }
            }
            Section {
                ForEach(v.socialKeys, id: \.self) { key in AccountRow(key: key) }
                AddLine(title: "Add a Website…") { model.addingAccount = true }
            } header: {
                Text("Websites")
            } footer: {
                if !waiting.isEmpty {
                    Text("Still to lock again with a new password: \(Words.list(waiting.map { v.platform($0).label })).")
                }
            }
            Section { SavedLine() }
        }
        .confirmationDialog("Remove \(model.removing.map { v.platform($0).label } ?? "") from the list?",
                            isPresented: Binding(get: { model.removing != nil }, set: { if !$0 { model.removing = nil } }), presenting: model.removing) { key in
            Button("Remove") { model.removeAccount(key) }
        } message: { key in
            Text((v.accounts[key]?.state == .locked ? "Its password stays locked, just as it is." : "What's saved for it stays saved, encrypted.") + " Add the website again to get it back.")
        }
    }
}

/// The last line of a list: one more.
private struct AddLine: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                MarkView(mark: .plus, size: 19).frame(width: 27)
                Text(title).font(.text(16.5))
                Spacer()
            }
            .foregroundStyle(Ink.soft).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The top of a tab: the man who taught it, with what that tab is about in his hands, its name, and one line about it.
struct TabHeader<Beside: View>: View {
    let title: String
    let text: String
    var holding: Portrait.Item?
    @ViewBuilder var beside: Beside

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Portrait(size: 188, holding: holding)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.hand(42))
                Text(text)
                    .font(.text(14.5)).foregroundStyle(Ink.soft).lineSpacing(2)
                    .lineLimit(2, reservesSpace: true)  // so the title stays put from tab to tab
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            beside
        }
    }
}

extension TabHeader where Beside == EmptyView {
    init(title: String, text: String, holding: Portrait.Item? = nil) { self.init(title: title, text: text, holding: holding) {} }
}

/// One account: a small drawing, its name, one action (or a quiet "Until Mon, Dec 21"), and a ⋯ menu.
struct AccountRow: View {
    @EnvironmentObject var model: AppModel
    let key: String
    @State private var over = false

    var body: some View {
        let list = model.vaultName(for: key) == "backup" ? model.backup : model.main
        let info = list.accounts[key]
        let p = list.platform(key)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 13) {
                Boil(on: over) { PlatformTile(platform: p, size: 27, seed: 1 + $0) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.label).font(.text(16.5)).lineLimit(1)
                    if let sub = subtitle(info) {
                        Text(sub).font(.text(13)).foregroundStyle(Ink.soft).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                RowAction(key: key)
                RowMenu(key: key)
            }
            if info?.state == .locked, info?.method == "puzzle", let own = info?.vault, let done = info?.puzzleProgress, done < 1 {
                UnlockPanel(progress: done, solving: info?.solving == true, timer: info?.timer) { model.solve(own, $0) }
                    .padding(.leading, 40)
            }
        }
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .contextMenu { RowMenuItems(key: key) }
    }

    private func subtitle(_ info: AccountInfo?) -> String? {
        let login = info?.login ?? ""
        let base = login.isEmpty ? nil : login
        switch info?.state ?? .todo {
        case .saved: return [base, model.status?.protection.state == "none" ? "Saved, not protected yet" : (info?.note == true ? "Recovery saved" : "Not sealed")].compactMap { $0 }.joined(separator: " · ")
        case .signedIn: return "Still signed in for the codes"
        case .check: return "Not confirmed yet"
        case .locked:
            if info?.method == "puzzle" {
                let done = Int((info?.puzzleProgress ?? 0) * 100)
                let long = info?.puzzleDays.map { ": " + Words.length($0 * 86400) } ?? ""
                let since = SealWords.since(info?.lockedAt?.timeIntervalSince1970).map { ". " + $0.dropLast() } ?? ""
                return (info?.solving == true ? "Unlocking, \(done)% done" : "Puzzle locked\(long)" + (info?.puzzleProgress == nil ? "" : ", paused at \(done)%")) + since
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
                        if info?.puzzleProgress == nil {  // once it has started, the row has a timer of its own
                            StartUnlocking(length: (info?.puzzleDays ?? 0) * 86400) { model.solve(own, $0) }
                        }
                    } else if !big {
                        LockedUntil(date: info?.unlockDate ?? model.vault(vname).unlockDate)
                    }
                case .saved:
                    Button("Copy Password") { model.copySaved(key) }
                    if big { Button("Seal It…") { model.sealingSaved = key } }
                case .signedIn:
                    if big, info?.savedOnly == true { Button("Copy Password") { model.copySaved(key) } }
                    Button("Signed Out") { model.signedOut(key) }
                case .check:
                    Button(mailbox ? "Try Again…" : "Redo…") { model.startLock(key) }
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
        MoreButton(name: p.label) {
            RowMenu.items(model: model, key: key, vname: vname, list: list, info: info, state: state, mailbox: mailbox, p: p, own: own, open: open,
                          vaultName: vaultName, older: Array(older))
        }
    }

    @ViewBuilder static func items(model: AppModel, key: String, vname: String, list: VaultInfo, info: AccountInfo?, state: AccountInfo.State, mailbox: Bool,
                                    p: Platform, own: String?, open: Bool, vaultName: String, older: [OpenedSecret]) -> some View {
            if !older.isEmpty {
                MoreGroup("Copy an Older Password") {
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
                    MoreGroup("Copy an Older Password") {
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
                Button(mailbox ? "New Password…" : "Lock Again with a New Password…") { model.startLock(key) }
            }
            if !mailbox, vname != "backup" { Button("Edit…") { model.editingAccount = key } }
            if let url = p.url { Button("Open \(p.site)") { NSWorkspace.shared.open(url) } }
            if !mailbox {
                MoreGroup("Uses Mailbox") {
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
            if !mailbox, vname != "backup" {
                Divider()
                MoreDelete("Remove from List") { if model.keeps(key) { model.removing = key } else { model.removeAccount(key) } }
            } else if info != nil && info?.note != true && (info?.passwords ?? 0) + (info?.other ?? 0) == 0 && info?.plain == nil {
                Divider()
                MoreDelete("Remove from List") { model.removeAccount(key) }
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
    var solving = false
    var body: some View {
        PencilBar(fraction: fraction, busy: solving)
            .help("Unlocking: \(Int(fraction * 100))% of the puzzle solved")
    }
}

/// A quiet "Mon, Dec 21" with a padlock, for a locked account.
struct LockedUntil: View {
    let date: Date
    var body: some View {
        HStack(spacing: 11) {
            MarkView(mark: .lock, size: 15)
            Text(Words.shortDate(date)).highlighted(seed: UInt64(abs(date.timeIntervalSince1970)) % 900)
        }
        .foregroundStyle(Ink.soft)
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
            HStack(spacing: 13) {
                MarkView(mark: .cloud, size: 27, colour: 0x5AA9D6)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Backups").font(.text(16.5)).foregroundStyle(Ink.dark)
                    HStack(spacing: 6) {
                        MarkView(mark: good ? .ok : .warning, size: 14)
                        Text(good ? Words.list(places) : "A copy needs attention").font(.text(13)).foregroundStyle(Ink.soft)
                    }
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
                        Text(detail).foregroundStyle(Ink.soft)
                    } label: {
                        Label(label, mark: ok ? .ok : .warning)
                    }
                }
            } footer: {
                Text("If this Mac is lost, the iCloud copy still opens on its date.")
            }
            Section {
                ForEach(folders, id: \.self) { f in
                    LabeledContent {
                        HStack {
                            Text(connected.contains(f) ? "Up to Date" : "Not Connected").foregroundStyle(Ink.soft)
                            Button { change(["remove": f]) } label: { MarkView(mark: .minus, size: 14) }
                                .buttonStyle(.bare).accessibilityLabel("Stop copying here").help("Stop copying here. Nothing there is deleted.")
                        }
                    } label: {
                        Label((f as NSString).abbreviatingWithTildeInPath, mark: .drive)
                    }
                }
                Button("Add Folder…") { pickFolder() }
            } header: {
                Text("Extra Backup Folders")
            } footer: {
                Text("A USB drive, Dropbox or Google Drive.")
            }
            Section {
                let p = model.status?.protection ?? Protection()
                if p.state == "none" {
                    Button("Protect Saved Passwords…") { dismiss(); DispatchQueue.main.async { model.protecting = ProtectTarget(renewing: false) } }
                } else {
                    LabeledContent("Encryption", value: "On")
                    ForEach(model.passwordPlaces) { place in
                        LabeledContent {
                            Text(place.words).foregroundStyle(Ink.soft)
                        } label: {
                            Label(place.name, mark: place.complete ? .ok : .warning)
                        }
                    }
                    if p.readableLeft > 0 {
                        Label("\(p.readableLeft) readable password \(p.readableLeft == 1 ? "file is" : "files are") still in the Askesis folders", mark: .warning)
                    }
                    ForEach(p.unchecked, id: \.self) { u in
                        Label("Askesis isn't allowed to look in \(copyPlace(u))", mark: .warning)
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
        PencilPicker(title: "Seal For", selection: $preset, options: presets + [(0, "Custom")])
        .onChange(of: preset) { _, d in if d > 0 { set(days: d) } }
        PencilDate(title: "Date", date: Binding(get: { date }, set: { date = max($0, lowest); syncPreset() }), lowest: lowest)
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
        Poster(title: "Welcome to Askesis",
               text: "Give each account a password you never see, and seal it until a date.") {
            Portrait(size: 240)
        } actions: {
            Button("Get Started") { model.createVault("social", until: Date().addingTimeInterval(86400)) }
                .buttonStyle(.shaded).controlSize(.large)
                .disabled(model.busy)
                .keyboardShortcut(.defaultAction)
        }
        .background(alignment: .bottom) { Sea() }
    }
}

// MARK: - Sheets

/// The shared shape of every sheet: a grouped form with a title row, then Cancel and the default button.
struct SheetForm<Content: View>: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var model: AppModel
    let title: String
    var platform: Platform? = nil
    var iconPicker: Binding<String>? = nil
    let primary: String
    var primaryDisabled = false
    let action: () -> Void
    var showsCancel = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: title, platform: platform, iconPicker: iconPicker)
            Form { content }
            HStack(spacing: 12) {
                Spacer()
                if showsCancel { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                Button(primary, action: action).buttonStyle(.shaded).keyboardShortcut(.defaultAction).disabled(primaryDisabled)
            }
            .controlSize(.large)
            .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 24)
        }
        .modifier(SheetSize())
        .lockCurtain(sheet: true)
        .alert(model.errorTitle, isPresented: $model.showingError) { Button("OK") {} } message: { Text(model.errorText) }
    }
}

/// A sheet's title, centered above its form, with the account's icon.
struct SheetHeader: View {
    let title: String
    var platform: Platform? = nil
    var iconPicker: Binding<String>? = nil
    var body: some View {
        VStack(spacing: 13) {
            if let platform, let iconPicker {
                IconPickerButton(platform: platform, icon: iconPicker)
            } else if let platform {
                PlatformTile(platform: platform, size: 46)
            }
            Text(title).font(.hand(25)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30).padding(.top, 26).padding(.bottom, 4)
    }
}

/// Every sheet is a piece of the same paper, all the same width; the height fits what's on it.
struct SheetSize: ViewModifier {
    func body(content: Content) -> some View {
        content.frame(width: 520).onPaper().presentationSizing(.form.fitted(horizontal: false, vertical: true))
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
                Text("A new vault with a new date. You then lock each account again. The old vault is kept.")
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
                Text("3. Check it: ⋯, Copy, paste it somewhere and compare. Then delete the original.")
            } footer: {
                Text("Encrypted like your passwords, and sealed together with \(p.label).")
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
                PencilField(title: "What Is It?", text: $label, prompt: "Recovery code")
            } footer: {
                Text("Copy the text first. Askesis seals what's on the clipboard, then clears it. Delete any other copy.")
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
                PencilPicker(title: "Provider", selection: $provider,
                             options: Platform.mailProviders.map { ($0, $0 == "mail" ? "Other" : Platform.of($0).label) })
                PencilField(title: "Address", text: $address, prompt: "name@example.com")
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

/// Any website, under your own name for it: to add one, or to change one that's on the list.
struct WebsiteSheet: View {
    @EnvironmentObject var model: AppModel
    var editing: String?
    @State private var site = ""
    @State private var name = ""
    @State private var login = ""
    @State private var icon = ""
    @State private var guessed = ""  // the name that came from the address; yours is never replaced

    private var ready: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && (site.trimmingCharacters(in: .whitespaces).isEmpty || !Platform.host(site).isEmpty)
    }

    private var previewPlatform: Platform {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let host = Platform.host(site)
        let custom = icon.isEmpty ? nil : icon
        if let editing {
            let base = model.main.platform(editing)
            return base.named(trimmed.isEmpty ? base.label : trimmed, site: host, icon: custom)
        }
        let key = Platform.keyFor(trimmed) ?? Platform.keyFor(host) ?? "website"
        var p = Platform.of(key).named(trimmed, site: host, icon: custom)
        p.look = Platform.all.values.first { !$0.site.isEmpty && $0.site == host }?.key
        p.icon = custom
        return p
    }

    var body: some View {
        SheetForm(title: editing == nil ? "Add a Website" : "Edit \(model.main.platform(editing!).label)",
                  platform: previewPlatform, iconPicker: $icon, primary: editing == nil ? "Add" : "Save",
                  primaryDisabled: model.busy || !ready, action: {
                      let n = String(name.trimmingCharacters(in: .whitespaces).prefix(60)), l = login.trimmingCharacters(in: .whitespaces)
                      if let editing {
                          model.editAccount(editing, name: n, site: site, login: l, icon: icon)
                      } else {
                          model.addAccount(name: n, site: site, login: l, icon: icon)
                      }
                  }) {
            Section {
                PencilField(title: "Website", text: $site, prompt: "forum.example.com")
                PencilField(title: "Name", text: $name, prompt: "What you call it")
                PencilField(title: "Username or Email", text: $login, prompt: "Optional")
            } footer: {
                if editing == nil { Text("Next, make its new password and seal it.") }
            }
        }
        .onChange(of: site) { _, s in
            guard editing == nil, name.isEmpty || name == guessed else { return }
            let host = Platform.host(s)
            guessed = Platform.suggestions.first { $0.1 == host }?.0 ?? Platform.nameFor(host)
            name = guessed
        }
        .onAppear {
            guard let editing else { return }
            let p = model.main.platform(editing)
            name = p.label; site = p.site; login = model.main.accounts[editing]?.login ?? ""
            icon = model.main.accounts[editing]?.icon ?? ""
        }
    }
}

/// Clickable icon above the Website sheet title, opening a Notion-style icon picker popover.
struct IconPickerButton: View {
    let platform: Platform
    @Binding var icon: String
    @State private var open = false
    @State private var over = false

    private var hasVisual: Bool { !icon.isEmpty || platform.mark != nil || !platform.label.isEmpty }

    var body: some View {
        Button { open.toggle() } label: {
            VStack(spacing: 5) {
                ZStack {
                    if hasVisual {
                        PlatformTile(platform: platform, size: 46)
                    } else {
                        MarkView(mark: .plus, size: 22)
                            .frame(width: 46, height: 46)
                            .background {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(Ink.faint, style: StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
                            }
                    }
                }
                .padding(6)
                .background {
                    if over || open {
                        RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.05))
                    }
                }
                Text(hasVisual ? (over || open ? "Change icon" : "Icon") : "Add icon")
                    .font(.text(11.5))
                    .foregroundStyle(over || open ? Ink.dark : Ink.hint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help("Pick an icon")
        .accessibilityLabel(icon.isEmpty ? "Pick an icon" : "Change icon")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            IconPickerPopover(icon: $icon, pencil: platform.pencil) { open = false }
        }
    }
}

/// Popover for choosing a hand-drawn pencil mark and its coloured-pencil swatch.
private struct IconPickerPopover: View {
    @Binding var icon: String
    let pencil: UInt32
    let dismiss: () -> Void

    private static let drawnMarks: [Mark] = [
        .globe, .chat, .camera, .briefcase, .note, .arrowUp, .cross, .envelope,
        .cloud, .at, .person, .lock, .key, .clock, .calendar, .paper,
        .drive, .clipboard, .book, .star, .heart, .bolt, .play, .bell,
        .home, .bag, .tag, .bookmark, .compass, .flame, .cup, .ok, .circle,
    ]

    private var current: (mark: Mark?, color: UInt32?, emoji: String?) { Platform.parseIcon(icon) }
    private var activeColor: UInt32 { current.color ?? pencil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Icon & Colour")
                    .font(.hand(16))
                    .foregroundStyle(Ink.dark)
                Spacer()
                if !icon.isEmpty {
                    Button("Default") { icon = ""; dismiss() }
                        .buttonStyle(.plain)
                        .font(.text(12.5))
                        .foregroundStyle(Ink.soft)
                }
            }

            // Colour swatches
            HStack(spacing: 7) {
                ForEach(Platform.iconPalette, id: \.1) { name, hex in
                    let selected = current.color == hex || (current.color == nil && pencil == hex)
                    Button {
                        icon = Platform.encodeIcon(mark: current.mark, color: hex)
                    } label: {
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 20, height: 20)
                            .overlay {
                                if selected {
                                    Circle()
                                        .strokeBorder(Ink.dark, lineWidth: 1.8)
                                        .padding(-2.5)
                                }
                            }
                            .contentShape(Circle().inset(by: -3))
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(name)
                }
            }

            Rule(width: 1, seed: 55).fill(Ink.paleLead).frame(height: 3)

            // Hand-drawn symbols grid
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 6), count: 7), spacing: 8) {
                ForEach(Self.drawnMarks, id: \.self) { mark in
                    let selected = current.mark == mark
                    Button {
                        icon = Platform.encodeIcon(mark: mark, color: current.color)
                        dismiss()
                    } label: {
                        MarkView(mark: mark, size: 22, colour: activeColor)
                            .frame(width: 34, height: 34)
                            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.black.opacity(0.1) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(mark.rawValue.capitalized)
                    .accessibilityLabel(mark.rawValue)
                }
            }
        }
        .padding(14)
        .frame(width: 312)
        .background(Ink.paper)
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
                Text("Nothing changes on \(p.label). The unsealed copies are deleted.")
            }
        }
        .confirmationDialog("Seal this password?", isPresented: $ask) {
            Button("Seal") { model.sealSaved(account, choice) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(choice.method == "puzzle" ? "It opens after \(choice.computing), once you start unlocking."
                                            : "You can't open it before \(Words.when(choice.date, year: true)).")
        }
        .onAppear {
            let main = model.main.unlockDate
            choice.date = main > Date().addingTimeInterval(3600) ? main : Date().addingTimeInterval(7 * 86400)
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
                    Text(newPassword ? "You'll paste a new one on \(p.label). The old one is kept too."
                                     : "Nothing changes on \(p.label).")
                }
            }
            SealOptions(choice: $choice, allowUnsealed: false)
        }
        .confirmationDialog("Lock it again?", isPresented: $ask) {
            Button("Lock Again") { model.reseal(account, choice) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(choice.method == "puzzle" ? "It opens after \(choice.computing), once you start unlocking."
                                            : "You can't open it before \(Words.when(choice.date, year: true)).")
        }
        .onAppear {
            let info = model.main.accounts[account]
            choice.method = info?.method == "puzzle" ? "puzzle" : "both"  // a date always comes with a backup puzzle now
            choice.date = Date().addingTimeInterval(7 * 86400)
            if choice.method == "puzzle", let d = info?.puzzleDays { choice.puzzleDays = max(1, d.rounded()) }
        }
    }
}

/// Askesis opens locked: Touch ID (or the Mac's password) first, like the Passwords app. The finger is asked for right here.
struct LockScreen: View {
    @EnvironmentObject var model: AppModel

    private var text: String {
        if model.asking == .slow { return "Still getting ready. If macOS asks for permission, choose Allow." }
        guard model.canTouch else { return "Unlock with your Mac's password." }
        return model.authFailed ? "Not unlocked. Try again, or use your Mac's password." : "Unlock with Touch ID or your Mac's password."
    }

    private var gettingReady: Bool { model.asking == .starting || model.asking == .slow }

    var body: some View {
        Poster(title: "Askesis Is Locked", text: text) {
            Portrait(size: 250, asleep: true)
        } actions: {
            if model.canTouch, !model.authFailed {
                TouchSpot(view: model.touchView)
                Button("Use Password…") { model.passwordPressed() }.buttonStyle(.underlined).keyboardShortcut(.defaultAction)
            } else {
                Button(gettingReady ? "Unlocking…" : model.authFailed ? "Try Again" : "Unlock") { model.unlockPressed() }
                    .buttonStyle(.shaded).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                if model.canTouch { Button("Use Password…") { model.passwordPressed() }.buttonStyle(.underlined) }
            }
            if model.status?.protection.state == "locked" { Button("Use Recovery Key…") { model.recovering = true }.buttonStyle(.underlined) }
        }
        .background(alignment: .bottom) { Sea() }
    }
}

/// Apple's Touch ID sign while it waits for a finger. While Askesis is behind another app nothing waits, and a drawn one keeps its place.
private struct TouchSpot: View {
    let view: LAAuthenticationView?

    var body: some View {
        ZStack {
            if let view {
                Hosted(view: view).id(ObjectIdentifier(view))
            } else {
                MarkView(mark: .touch, size: 44).opacity(0.35).accessibilityHidden(true)
            }
        }
        .frame(width: 64, height: 64)
    }

    private struct Hosted: NSViewRepresentable {
        let view: LAAuthenticationView
        func makeNSView(context: Context) -> LAAuthenticationView { view }
        func updateNSView(_ v: LAAuthenticationView, context: Context) {}
    }
}
