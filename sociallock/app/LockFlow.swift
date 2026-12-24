// Askesis: locking one account, step by step, in a sheet.

import SwiftUI

@MainActor
final class LockFlow: ObservableObject, Identifiable {
    enum Step: Int { case password, confirm, done, failed }

    let id = UUID()
    unowned let model: AppModel
    var vault: String
    let account: String
    @Published var step: Step = .password
    @Published var login = ""
    @Published var entryId: String?
    @Published var hasCurrent = false
    @Published var copiedNew = false
    @Published var copiedCurrent = false
    @Published var working = false
    @Published var saved: [String] = []  // copy folders the new password was saved to (and verified)
    @Published var expected: [String] = []
    @Published var choice = SealChoice() // sealed (date / puzzle / both) or saved plainly (Mac + iCloud)
    @Published var plainMode = false     // this password was saved plainly, not sealed
    var relockWith: SealChoice?          // lock an open account again with a NEW password: make its new vault first

    init(model: AppModel, vault: String, account: String) {
        self.model = model
        self.vault = vault
        self.account = account
        let main = model.main.unlockDate
        choice.date = main > Date().addingTimeInterval(3600) ? main : Date().addingTimeInterval(7 * 86400)
    }

    /// The account list (with each account's facts): the backup vault's for Tuta, else the main vault's.
    var vaultInfo: VaultInfo { vault == "backup" ? model.backup : model.main }
    var platform: Platform { vaultInfo.platform(account) }
    var isMailboxAccount: Bool { account == "tuta" || vaultInfo.isMailbox(account) }

    /// How it's sealed can still be chosen: nothing is sealed for it yet, and it isn't being re-locked
    /// with the main vault or living in the backup vault (Tuta).
    var canChooseSeal: Bool {
        guard vault != "backup" else { return false }
        let info = vaultInfo.accounts[account]
        if model.main.pendingRelock.contains(account) { return false }
        return (info?.passwords ?? 0) == 0 && (info?.other ?? 0) == 0
    }

    /// Leaving now would drop a password the site may already have.
    var midChange: Bool { entryId != nil && (step == .password || step == .confirm) }

    func go(_ s: Step) {
        withAnimation(.smooth(duration: 0.3)) { step = s }
    }

    private var factsVault: String { vault == "backup" ? "backup" : "social" }  // where account facts are kept

    /// Makes the new password and keeps it the chosen way, before it's ever used, so it can't get lost.
    func makePassword() {
        working = true
        if choice.seal || !canChooseSeal || relockWith != nil { model.lockScene = LockScene(kind: .locking, title: "Making the Lock…", text: "The new password goes straight into it.", inSheet: true) }
        let seal = choice.seal, choose = canChooseSeal, how = choice.body, key = account
        model.run {
            defer {
                self.working = false
                if self.model.lockScene?.inSheet == true { self.model.lockScene = nil }
            }
            try self.model.needProtection()
            // Make sure it's on the list (as a mailbox), with its address.
            var facts: [String: Any] = ["vault": self.factsVault, "account": key, "login": self.login]
            if self.isMailboxAccount && self.factsVault == "social" {
                facts["role"] = "mailbox"
                facts["provider"] = Platform.all[self.platform.key] != nil ? self.platform.key : "mail"
            }
            try await self.model.callStatus("account", facts)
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
            if ok && !self.plainMode {
                let v = self.model.vault(self.vault), name = self.account == "tuta" ? "Tuta" : self.platform.label
                self.model.lockFlow = nil
                self.model.locked(name, SealWords.locked(until: v.method == "puzzle" ? nil : v.unlockDate, puzzle: (v.puzzleDays ?? 0) * 86400))
                return
            }
            self.go(ok ? .done : .failed)
            if ok { Epictetus.smile() }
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
        let a = account
        model.lockFlow = nil
        DispatchQueue.main.async { self.model.startLock(a) }
    }
}

// MARK: - The sheet

/// The password sheet: a form, and a row of buttons.
struct LockSheet: View {
    @ObservedObject var flow: LockFlow
    @EnvironmentObject var model: AppModel
    @State private var askCancel = false
    @State private var askSeal = false

    private var name: String { flow.account == "tuta" ? "Tuta" : flow.platform.label }
    private var sealing: Bool { flow.relockWith != nil || !flow.canChooseSeal || flow.choice.seal }
    private var opensText: String {
        let c = flow.relockWith ?? flow.choice
        switch c.method {
        case "puzzle": return "It opens after \(c.computing), once you start unlocking."
        default: return "You can't open it before \(Words.when(c.date, year: true))."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if flow.step == .done {
                doneView.frame(maxHeight: .infinity)
            } else {
                SheetHeader(title: "New Password for \(name)", platform: flow.platform)
                Form { content }
            }
            footer
        }
        .modifier(SheetSize())
        .lockCurtain(sheet: true)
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
        case .password: passwordStep
        case .confirm:
            Section {
                Text("Did \(name) take the new password?")
            } footer: {
                Text("The clipboard is cleared either way.")
            }
        case .done: EmptyView()
        case .failed:
            Section {
                Text("The new password is kept anyway, in case the site did take it. Your current password still works if the change didn't go through.")
                    .fixedSize(horizontal: false, vertical: true)
            } header: { Text("Didn't Work") }
        }
    }

    @ViewBuilder private var passwordStep: some View {
        if flow.entryId == nil {
            Section {
                PencilField(title: flow.isMailboxAccount ? "Address" : "Username or Email", text: $flow.login, prompt: "Optional")
            }
            if let again = flow.relockWith {
                Section { LabeledContent("Seal", value: again.summary) } footer: { Text("The current password is kept too.") }
            } else if flow.canChooseSeal {
                SealOptions(choice: $flow.choice)
            } else {
                let v = flow.model.vault(flow.vault)
                Section { LabeledContent("Sealed Until", value: Words.when(v.unlockDate)) }
            }
        } else {
            Section {
                if flow.hasCurrent {
                    LabeledContent("Current Password") {
                        Button(flow.copiedCurrent ? "Copy Again" : "Copy") { flow.copy("current") }
                    }
                }
                LabeledContent("New Password") {
                    Button(flow.copiedNew ? "Copy Again" : "Copy") { flow.copy("new") }.buttonStyle(.shaded)
                }
            } header: {
                Text("On \(name)'s Change-Password Page")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if let url = flow.platform.url {
                        Button("Open \(flow.platform.site)") { NSWorkspace.shared.open(url) }.buttonStyle(.underlined)
                    }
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

    /// A saved password. A sealed one ends with the big lock instead.
    private var doneView: some View {
        Poster(title: "\(name)'s Password Is Saved", text: "Copy it from Askesis any time.") {
            Portrait(size: 170)
        } actions: {}
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 10) {
            Spacer()
            switch flow.step {
            case .done:
                Button("Done") { flow.cancel() }.buttonStyle(.shaded).keyboardShortcut(.defaultAction)
            case .failed:
                Button("Close") { flow.cancel() }
                Button("Try Again") { flow.restart() }.buttonStyle(.shaded).keyboardShortcut(.defaultAction)
            case .confirm:
                Button("No, It Didn't Work") { flow.confirm(false) }.disabled(flow.working)
                Button("Yes, It's Changed") { flow.confirm(true) }.buttonStyle(.shaded).keyboardShortcut(.defaultAction).disabled(flow.working)
            case .password where flow.entryId == nil:
                Button("Cancel") { flow.cancel() }.keyboardShortcut(.cancelAction)
                Button(sealing ? "Create and Seal…" : "Create Password") {
                    if sealing { askSeal = true } else { flow.makePassword() }
                }
                .buttonStyle(.shaded)
                .keyboardShortcut(.defaultAction)
                .disabled(flow.working)
            default:
                Button("Cancel") { if flow.midChange { askCancel = true } else { flow.cancel() } }
                    .keyboardShortcut(.cancelAction)
                Button("Next") { flow.go(.confirm) }.buttonStyle(.shaded).keyboardShortcut(.defaultAction).disabled(!flow.copiedNew)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 30).padding(.top, 8).padding(.bottom, 24)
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
            Label(Words.list(places), mark: ok ? .ok : .warning)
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
