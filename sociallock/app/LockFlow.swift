// Askesis: locking one account, step by step, in a sheet tinted with that account's colour.
// Social accounts get the full walk-through; mailboxes get the short "New Password" one.

import SwiftUI

@MainActor
final class LockFlow: ObservableObject, Identifiable {
    enum Step: Int, CaseIterable { case account, prepare, password, confirm, signedIn, logout, done, failed }

    let id = UUID()
    unowned let model: AppModel
    var vault: String
    @Published var step: Step = .account
    @Published var account = ""
    @Published var otherName = ""
    @Published var login = ""
    @Published var mailbox = ""
    @Published var ticked: Set<String> = []
    @Published var entryId: String?
    @Published var hasCurrent = false
    @Published var copiedNew = false
    @Published var copiedCurrent = false
    @Published var working = false
    @Published var forward = true
    @Published var signUp = false        // a mailbox: you stay signed in for the codes, and sign out later
    @Published var saved: [String] = []  // copy folders the new password was saved to (and verified)
    @Published var expected: [String] = []
    @Published var choice = SealChoice() // sealed (date / puzzle / both) or saved plainly (Mac + iCloud)
    @Published var plainMode = false     // this password was saved plainly, not sealed
    var finishing = false                // signing out of a mailbox once its accounts are locked
    var quick = false                    // just "make a password, paste it, done"
    var relockWith: SealChoice?          // lock an open account again with a NEW password: make its new vault first

    init(model: AppModel, vault: String) {
        self.model = model
        self.vault = vault
        if vault == "backup" { account = "tuta" }
        let main = model.main.unlockDate
        choice.date = main > Date().addingTimeInterval(3600) ? main : Date().addingTimeInterval(7 * 86400)
        choice.puzzleDays = max(60, choice.dateDays * 2)
    }

    /// The account list (with each account's facts): the backup vault's for Tuta, else the main vault's.
    var vaultInfo: VaultInfo { vault == "backup" ? model.backup : model.main }
    var platform: Platform { account.isEmpty || account == "other" ? Platform.of("?") : vaultInfo.platform(account) }
    var isSocial: Bool { vault == "social" && !account.isEmpty && !vaultInfo.isMailbox(isOther ? resolvedName : account) }
    var choices: [String] {
        vault == "backup" ? ["tuta"]
            : Array(NSOrderedSet(array: model.main.pendingRelock + model.main.socialKeys + model.main.mailboxKeys)) as? [String] ?? Platform.order
    }
    var isOther: Bool { account == "other" }
    var resolvedName: String { (isOther ? otherName : account).trimmingCharacters(in: .whitespaces).lowercased() }
    var nameIsValid: Bool { resolvedName.range(of: "^[a-z0-9][a-z0-9_-]{0,29}$", options: .regularExpression) != nil }

    var isMailboxAccount: Bool { account == "tuta" || (!account.isEmpty && vaultInfo.isMailbox(account)) }
    private var mailboxWords: String { vaultInfo.mailboxText(vaultInfo.mailboxOf(account) ?? "proton") }

    /// How it's sealed can still be chosen: nothing is sealed for it yet, and it isn't being re-locked
    /// with the main vault or living in the backup vault (Tuta).
    var canChooseSeal: Bool {
        guard vault != "backup", !account.isEmpty, !isOther || nameIsValid else { return false }
        let key = isOther ? resolvedName : account
        let info = vaultInfo.accounts[key]
        if model.main.pendingRelock.contains(key) { return false }
        return (info?.passwords ?? 0) == 0 && (info?.other ?? 0) == 0
    }

    var checklist: [CheckItem] {
        if step == .logout { return finishing ? platform.finishItems(mailbox: mailboxWords) : platform.logoutItems }
        return platform.prepItems(mailbox: mailboxWords)
    }
    var allTicked: Bool { checklist.allSatisfy { ticked.contains($0.id) } }

    /// Leaving now would drop a password the site may already have.
    var midChange: Bool { entryId != nil && (step == .password || step == .confirm) }

    func go(_ s: Step) {
        forward = s.rawValue >= step.rawValue
        withAnimation(.smooth(duration: 0.3)) { step = s; ticked = [] }
    }

    private var factsVault: String { vault == "backup" ? "backup" : "social" }  // where account facts are kept

    func next() {
        switch step {
        case .account:
            guard nameIsValid else { return }
            account = resolvedName
            // Remember the login (and which mailbox it uses) before anything is sealed.
            var fields: [String: Any] = ["vault": factsVault, "account": account, "login": login]
            if isSocial && !mailbox.isEmpty { fields["mailbox"] = mailbox }
            working = true
            model.run {
                defer { self.working = false }
                try await self.model.callStatus("account", fields)
                self.go(.prepare)
            }
        case .prepare: go(.password)
        case .password: go(.confirm)
        case .logout:
            guard finishing else { go(.done); return }
            working = true
            model.run {
                defer { self.working = false }
                try await self.model.callStatus("account", ["vault": self.factsVault, "account": self.account, "stage": ""])
                self.go(.done)
            }
        default: break
        }
    }

    func back() {
        if step == .prepare { go(.account) }
    }

    /// Makes the new password and keeps it the chosen way, before it's ever used, so it can't get lost.
    func makePassword() {
        working = true
        let seal = choice.seal, choose = canChooseSeal, how = choice.body, key = account
        model.run {
            defer { self.working = false }
            try self.model.needProtection()
            if self.quick {  // make sure it's on the list (as a mailbox), with its address
                var facts: [String: Any] = ["vault": self.factsVault, "account": key, "login": self.login]
                if self.isMailboxAccount && self.factsVault == "social" {
                    facts["role"] = "mailbox"
                    facts["provider"] = Platform.all[self.platform.key] != nil ? self.platform.key : "mail"
                }
                try await self.model.callStatus("account", facts)
            }
            if !seal {
                let r = try await self.model.call("save", ["vault": self.factsVault, "account": key, "login": self.login],
                                                  as: SealReply.self)
                withAnimation(.smooth(duration: 0.25)) {
                    self.plainMode = true
                    self.entryId = r.entry_id
                    self.hasCurrent = r.has_current
                    self.saved = r.saved ?? []
                    self.expected = r.expected ?? []
                }
                return
            }
            if let again = self.relockWith {  // the old vault is kept (its password is offered as "current")
                var body = again.body
                body["vault"] = self.vault
                try await self.model.callStatus("relock", body)
            } else if choose {
                // A vault just for this account: by date, puzzle, or both. Takes a few seconds.
                var body = how
                body["account"] = key
                try await self.model.callStatus("own-date", body)
                self.vault = "own-" + key
            }
            var body: [String: Any] = ["vault": self.vault, "account": key]
            if !self.login.isEmpty { body["login"] = self.login }
            let r = try await self.model.call("seal", body, as: SealReply.self)
            withAnimation(.smooth(duration: 0.25)) {
                self.entryId = r.entry_id
                self.hasCurrent = r.has_current
                self.saved = r.saved ?? []
                self.expected = r.expected ?? []
            }
            if r.copies < r.copies_expected {
                self.model.show("Sealed on this Mac, but only \(r.copies) of \(r.copies_expected) copies saved. See Saved Copies.", bad: true)
            }
        }
    }

    /// The vault (or the account list, for a plain save) the engine knows this entry by.
    private var entryVault: String { plainMode ? factsVault : vault }

    func copy(_ what: String) {
        guard let entryId else { return }
        model.run {
            let r = try await self.model.call("copy", ["vault": self.entryVault, "what": what, "entry_id": entryId], as: ClipReply.self)
            self.model.clipUntil = Date(timeIntervalSince1970: r.clip_until)
            if what == "new" { self.copiedNew = true } else { self.copiedCurrent = true }
            self.model.show(what == "new" ? "Copied. Paste it on the site." : "Current password copied.")
        }
    }

    func confirm(_ ok: Bool) {
        guard let entryId else { return }
        working = true
        model.run {
            defer { self.working = false }
            let data = try await self.model.bridge.call("confirm", ["vault": self.entryVault, "entry_id": entryId, "ok": ok])
            if let s = try? JSONDecoder().decode(AppStatus.self, from: data) { self.model.apply(s) }
            if (try? JSONDecoder().decode(ConfirmReply.self, from: data))?.relock_done == true {
                self.model.show("Every account has a new password. The old vault was deleted.")
            }
            self.model.clipUntil = nil
            self.entryId = nil
            if ok && self.signUp {
                // In use, but you stay signed in for the codes until its accounts are locked.
                try await self.model.callStatus("account", ["vault": self.factsVault, "account": self.account, "stage": "signed-in"])
                self.go(.signedIn)
            } else {
                self.go(ok ? (self.quick ? .done : .logout) : .failed)
            }
        }
    }

    func cancel() {
        if let entryId, midChange {
            model.run { _ = try await self.model.bridge.call("discard", ["vault": self.entryVault, "entry_id": entryId]) }
            model.clipUntil = nil
        }
        model.lockFlow = nil
        Task { await model.refresh(quiet: true) }
    }

    func restart() {
        let a = account, q = quick, v = vault.hasPrefix("own-") ? "social" : vault
        model.lockFlow = nil
        DispatchQueue.main.async { self.model.startLock(a, in: v, quick: q) }
    }

    func sealRecoveryCode() {
        model.lockFlow = nil
        DispatchQueue.main.async { self.model.sealTextFor = SealTarget(vault: self.factsVault, account: self.account) }
    }

    func another() {
        model.lockFlow = nil
        DispatchQueue.main.async { self.model.startLock(nil, in: "social") }
    }
}

// MARK: - The sheet

/// The password sheet: a grouped form like System Settings sheets, with a standard button row.
struct LockSheet: View {
    @ObservedObject var flow: LockFlow
    @EnvironmentObject var model: AppModel
    @State private var askCancel = false
    @State private var askSeal = false

    private var name: String { flow.account == "tuta" ? "Tuta" : flow.platform.label }
    private var title: String {
        flow.finishing ? "Sign Out of \(name)" : flow.account.isEmpty ? "New Password" : "New Password for \(name)"
    }
    private var sealing: Bool { flow.relockWith != nil || !flow.canChooseSeal || flow.choice.seal }
    private var opensText: String {
        let c = flow.relockWith ?? flow.choice
        switch c.method {
        case "puzzle": return "It opens after about \(Int(c.puzzleDays)) days of computing, once you start unlocking."
        default: return "You can't open it before \(Words.when(c.date, year: true))."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if flow.step == .done || flow.step == .signedIn {
                doneView.frame(maxHeight: .infinity)
            } else {
                SheetHeader(title: title, platform: flow.account.isEmpty || flow.isOther ? nil : flow.platform)
                Form { content }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
            }
            footer
        }
        .modifier(SheetSize())
        .alert(model.errorTitle, isPresented: $model.showingError) { Button("OK") {} } message: { Text(model.errorText) }
        .confirmationDialog("Stop here?", isPresented: $askCancel) {
            Button("Stop and Keep the New Password", role: .destructive) { flow.cancel() }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text(flow.plainMode
                 ? "The new password stays saved, and the one before it too, in case the site already took it."
                 : "The new password stays sealed, in case the site already took it. Nothing is lost.")
        }
        .confirmationDialog("Seal this password?", isPresented: $askSeal) {
            Button("Create and Seal") { flow.makePassword() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(opensText)
        }
    }

    // MARK: steps

    @ViewBuilder private var content: some View {
        switch flow.step {
        case .account: accountStep
        case .prepare: checklistStep(footer: "Do these on \(name) first. Nothing changes here yet.")
        case .password: passwordStep
        case .confirm:
            Section {
                Text("Did \(name) take the new password?")
            } footer: {
                Text("The clipboard is cleared either way.")
            }
        case .signedIn, .done: EmptyView()
        case .failed:
            Section {
                Text("The new password is kept anyway, in case the site did take it. Your current password still works if the change didn't go through.")
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Didn't Work") }
        case .logout: checklistStep(footer: flow.finishing ? "Every account that uses \(name) is locked, so it's time to close it too."
                                                           : "Last: make sure nothing is still signed in.")
        }
    }

    @ViewBuilder private var accountStep: some View {
        Section {
            Picker("Account", selection: $flow.account) {
                ForEach(flow.choices, id: \.self) { key in Text(flow.vaultInfo.platform(key).label).tag(key) }
                if flow.vault != "backup" { Text("Other").tag("other") }
            }
            if flow.isOther {
                TextField("Name", text: $flow.otherName, prompt: Text("e.g. reddit"))
            }
            TextField(flow.isMailboxAccount ? "Address" : "Username or Email", text: $flow.login, prompt: Text("Optional"))
        }
    }

    private func checklistStep(footer: String) -> some View {
        Section {
            ForEach(flow.checklist) { item in CheckRow(item: item, flow: flow) }
        } footer: {
            Text(footer)
        }
    }

    @ViewBuilder private var passwordStep: some View {
        if flow.entryId == nil {
            Section {
                TextField(flow.isMailboxAccount ? "Address" : "Username or Email", text: $flow.login, prompt: Text("Optional"))
            }
            if let again = flow.relockWith {
                Section { LabeledContent("Seal", value: again.summary) } footer: { Text("The current password is kept too.") }
            } else if flow.canChooseSeal {
                SealOptions(choice: $flow.choice)
            } else {
                let v = flow.model.vault(flow.vault)
                Section { LabeledContent("Sealed Until", value: Words.when(v.unlockDate)) }
            }
            Section {
                ForEach(flow.platform.prepItems(mailbox: "your email").dropLast() + flow.platform.logoutItems) { item in
                    CheckRow(item: item, flow: flow)
                }
            } header: {
                Text("Checklist for \(name)")
            } footer: {
                Text("If your browser offers to save the password, choose Never.")
            }
        } else {
            Section {
                if flow.hasCurrent {
                    LabeledContent("Current Password") {
                        Button(flow.copiedCurrent ? "Copy Again" : "Copy") { flow.copy("current") }
                    }
                }
                LabeledContent("New Password") {
                    Button(flow.copiedNew ? "Copy Again" : "Copy") { flow.copy("new") }.buttonStyle(.borderedProminent)
                }
            } header: {
                Text("On \(name)'s Change-Password Page")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Paste it as the new password. It's never shown. Where: \(flow.platform.passwordWhere.replacingOccurrences(of: " → ", with: " › "))")
                    if let until = model.clipUntil, until > Date() {
                        HStack(spacing: 4) {
                            Text("Clipboard clears in")
                            Text(timerInterval: Date.now...until, countsDown: true).monospacedDigit()
                        }
                    }
                }
            }
            Section {
                SavedRow(saved: flow.saved, expected: flow.expected, onMac: !flow.plainMode,
                         title: flow.plainMode ? "Encrypted, Not Sealed" : "Sealed")
            }
        }
    }

    private var doneView: some View {
        let v = flow.model.vault(flow.vault)
        return ContentUnavailableView {
            Label {
                Text(flow.plainMode ? "\(name)'s Password Is Saved" : flow.finishing ? "\(name) Is Locked and Signed Out" : "\(name) Is Locked")
            } icon: {
                Image(systemName: flow.plainMode ? "key.fill" : "lock.fill").symbolEffect(.bounce, value: flow.step == .done)
            }
        } description: {
            Text(flow.plainMode ? "Not sealed. Copy it from Askesis any time."
                 : v.method == "puzzle" ? "It opens after about \(Int(v.puzzleDays ?? 0)) days of computing, once you start unlocking."
                 : "Until \(Words.when(v.unlockDate)).")
        }
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 10) {
            if flow.step == .prepare { Button("Back") { flow.back() } }
            Spacer()
            switch flow.step {
            case .done, .signedIn:
                Button("Done") { flow.cancel() }.keyboardShortcut(.defaultAction)
            case .failed:
                Button("Close") { flow.cancel() }
                Button("Try Again") { flow.restart() }.keyboardShortcut(.defaultAction)
            case .confirm:
                Button("No, It Didn't Work") { flow.confirm(false) }.disabled(flow.working)
                Button("Yes, It's Changed") { flow.confirm(true) }.keyboardShortcut(.defaultAction).disabled(flow.working)
            case .password where flow.entryId == nil:
                Button("Cancel") { flow.cancel() }.keyboardShortcut(.cancelAction)
                Button(sealing ? "Create and Seal…" : "Create Password") {
                    if sealing { askSeal = true } else { flow.makePassword() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(flow.working)
            default:
                Button("Cancel") { if flow.midChange { askCancel = true } else { flow.cancel() } }
                    .keyboardShortcut(.cancelAction)
                if let label = nextLabel {
                    Button(label) { flow.next() }.keyboardShortcut(.defaultAction).disabled(!nextEnabled)
                }
            }
        }
        .controlSize(.large)
        .padding(20)
    }

    private var nextLabel: String? {
        switch flow.step {
        case .account, .prepare: return "Next"
        case .password: return "Next"
        case .logout: return flow.finishing ? "Signed Out" : "Done"
        default: return nil
        }
    }

    private var nextEnabled: Bool {
        switch flow.step {
        case .account: return !flow.account.isEmpty && flow.nameIsValid && !flow.working
        case .prepare, .logout: return flow.allTicked && !flow.working
        case .password: return flow.copiedNew
        default: return false
        }
    }
}

/// Where a new password was kept: sealed (this Mac + each copy) or saved (this Mac, Documents, iCloud Drive).
struct SavedRow: View {
    let saved: [String]
    let expected: [String]
    var onMac = true
    var title = "Saved"
    var body: some View {
        let places = (onMac ? ["This Mac"] : []) + expected.map { plainPlace($0) }
        let ok = saved.count == expected.count
        LabeledContent(title) {
            Label(Words.list(places), systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .foregroundStyle(.secondary)
        }
    }

    private func plainPlace(_ p: String) -> String {
        if p.contains("Mobile Documents") { return "iCloud Drive" }
        if p.contains("Application Support") { return "This Mac" }
        if p.contains("/Documents/") { return "Documents" }
        // an extra backup folder: ".../<drive or folder>/SocialLock/..." -> its name
        let parts = (p as NSString).pathComponents
        if let i = parts.lastIndex(of: "Askesis"), i > 0 { return parts[i - 1] }
        let last = (p as NSString).lastPathComponent
        return last.hasPrefix("SocialLock") ? "a copy folder" : last
    }
}

/// One step of a checklist: a checkbox, the step in body text, and where to find it underneath, all left-aligned.
struct CheckRow: View {
    let item: CheckItem
    @ObservedObject var flow: LockFlow

    var body: some View {
        let on = flow.ticked.contains(item.id)
        Button {
            if on { flow.ticked.remove(item.id) } else { flow.ticked.insert(item.id) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    .imageScale(.large)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text)
                        .foregroundStyle(on ? .secondary : .primary)
                    if !item.hint.isEmpty {
                        Text(item.hint).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint("Marks this step done")
    }
}
