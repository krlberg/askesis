// Askesis: protecting saved passwords. Setting it up, the paper recovery key, and unlocking with it.

import SwiftUI

/// First-time setup (or a new recovery key): explain, show the key once, check it was written down, then encrypt.
struct ProtectSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let renewing: Bool
    @State private var step = 0
    @State private var draft: ProtectionDraft?
    @State private var typed = ""
    @State private var wrong: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: title)
            Form { content }.formStyle(.grouped).scrollContentBackground(.hidden)
            HStack {
                if step == 2 { Button("Show the Key Again") { typed = ""; wrong = nil; step = 1 } }
                Spacer()
                if step < 3 { Button(step == 0 && !renewing ? "Not Now" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy) }
                Button(["Continue", "I've Written It Down", renewing ? "Use This Key" : "Encrypt My Passwords", "Done"][step]) { next() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || (step == 2 && VaultCrypto.normalize(typed).count != 32))
            }
            .controlSize(.large).padding(20)
        }
        .modifier(SheetSize())
        .interactiveDismissDisabled(model.busy || (step > 0 && step < 3))
        .alert(model.errorTitle, isPresented: $model.showingError) { Button("OK") {} } message: { Text(model.errorText) }
    }

    private var title: String {
        [renewing ? "New Recovery Key" : "Protect Your Passwords", "Your Recovery Key", "Check Your Recovery Key",
         renewing ? "Recovery Key Changed" : "Passwords Are Encrypted"][step]
    }

    @ViewBuilder private var content: some View {
        switch step {
        case 0:
            if renewing {
                Section { Text("Askesis makes a new recovery key, and the old one stops working. Connect your backup drives first: one that isn't connected keeps the old key until Askesis sees it again.") }
            } else {
                Section {
                    Label("Your saved passwords are encrypted on this Mac, in Documents and in iCloud Drive.", systemImage: "lock.doc")
                    Label("Passwords you seal get the same protection, and still open only on their date.", systemImage: "calendar.badge.lock")
                    Label("They open with Touch ID or your Mac's password.", systemImage: "touchid")
                    Label("If you lose this Mac, a recovery key on paper opens them on another one.", systemImage: "key")
                } footer: {
                    Text("Have a pen and paper ready.")
                }
            }
        case 1:
            Section {
                VStack(spacing: 10) {
                    let g = (draft?.recovery ?? "").split(separator: "-").map(String.init)
                    ForEach([0, 4], id: \.self) { row in
                        HStack(spacing: 18) {
                            ForEach(row..<row + 4, id: \.self) { i in Text(i < g.count ? g[i] : "").font(.title2.monospaced().weight(.semibold)) }
                        }
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
            } header: {
                Text("Write This on Paper")
            } footer: {
                Text("It's shown only now. Without it, a lost or broken Mac means the passwords are gone. Don't photograph it or save it on a device: anyone who has it and your files can read them. There are no letters I, L, O or U in it.")
            }
        case 2:
            Section {
                TextField("Recovery Key", text: $typed, prompt: Text("XXXX-XXXX-…"), axis: .vertical)
                    .font(.body.monospaced()).focused($focused).autocorrectionDisabled()
                    .onAppear { focused = true }
            } header: {
                Text("Type It From Your Paper")
            } footer: {
                if let wrong { Label(wrong, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor) }
                else { Text("Nothing changes until this matches. Dashes and capitals don't matter.") }
            }
        default:
            Section {
                if renewing {
                    Text("Destroy the paper with the old key, and keep the new one somewhere safe.")
                } else {
                    let p = model.status?.protection
                    if (p?.readableLeft ?? 0) == 0 && (p?.unchecked.isEmpty ?? true) {
                        Label("No readable password files are left.", systemImage: "checkmark.circle.fill").symbolRenderingMode(.multicolor)
                    } else {
                        Label("Some readable files couldn't be checked or removed. See Backups.", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
                    }
                    Label("Keep the paper somewhere safe, away from this Mac.", systemImage: "key")
                }
            } footer: {
                if !renewing { Text("iCloud keeps deleted files for about 30 days. To remove the old readable ones now, open iCloud.com, Drive, Recently Deleted. For passwords that were stored readable before, making a new one is safest.") }
            }
        }
    }

    private func next() {
        switch step {
        case 0:
            do { draft = try model.draftProtection(renewing: renewing); step = 1 } catch { model.show(error.localizedDescription, bad: true) }
        case 1: step = 2
        case 2:
            guard let draft else { return }
            do { try draft.check(typed) } catch { wrong = error.localizedDescription; return }
            wrong = nil
            model.run {
                try await model.commitProtection(draft)
                self.draft = nil
                typed = ""
                step = 3
            }
        default: dismiss()
        }
    }
}

/// A new key that isn't in use yet. Nothing is written until the recovery key has been typed back.
struct ProtectionDraft {
    let key: Data
    let recovery: String
    let header: [String: Any]
    let renewing: Bool

    func check(_ typed: String) throws {
        guard try VaultCrypto.recover(header, recovery: typed) == key else { throw CryptError(message: "That recovery key doesn't match.") }
    }
}

/// On a new Mac, or when Touch ID can't: the paper key.
struct RecoverySheet: View {
    @EnvironmentObject var model: AppModel
    var merging = false  // bring in passwords from an earlier setup, which has its own recovery key
    @State private var typed = ""
    var body: some View {
        SheetForm(title: merging ? "Add Passwords From Another Setup" : "Unlock With Recovery Key", primary: merging ? "Add" : "Unlock",
                  primaryDisabled: model.busy || VaultCrypto.normalize(typed).count != 32,
                  action: { merging ? model.mergeWithRecovery(typed) : model.unlockWithRecovery(typed) }) {
            Section {
                SecureField("Recovery Key", text: $typed, prompt: Text("From your paper"))
            } footer: {
                Text(merging ? "The recovery key that belongs to the other passwords. They join these ones; nothing is replaced."
                    : "32 letters and numbers. After this, Touch ID opens Askesis on this Mac.")
            }
        }
    }
}
