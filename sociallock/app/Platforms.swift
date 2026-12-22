// Askesis: what to do on each site, step by step.

import Foundation

struct CheckItem: Hashable, Identifiable {
    let text: String
    let hint: String
    var id: String { text }
    /// A step written as a menu path ("Settings → Security → Log out all") becomes the action ("Log out all")
    /// with the path as its hint, so every row reads as one short instruction plus where to find it.
    init(_ text: String, _ hint: String = "") {
        var text = text, hint = hint
        let parts = text.replacingOccurrences(of: " → ", with: " › ").components(separatedBy: " › ")
        if hint.isEmpty, parts.count >= 3, !parts[0].contains("(") {
            let action = parts.last!
            text = action.prefix(1).uppercased() + action.dropFirst()
            hint = parts.dropLast().joined(separator: " › ")
        }
        self.text = text
        self.hint = hint.replacingOccurrences(of: " → ", with: " › ")
    }
}

struct Platform {
    let key: String
    let label: String
    let monogram: String
    let mailbox: Bool
    let vault: String
    let emailWhere: String
    let passwordWhere: String
    let extra: [String]
    let sessions: [String]
    let site: String

    static let socialOrder = ["discord", "instagram", "linkedin", "tiktok", "reddit", "x"]
    static let order = socialOrder + ["proton"]
    static let mailProviders = ["proton", "tuta", "gmail", "outlook", "icloud", "mail"]

    static let all: [String: Platform] = [
        "discord": Platform(key: "discord", label: "Discord", monogram: "D", mailbox: false, vault: "social",
            emailWhere: "User Settings → My Account → Email (and Phone → Remove)",
            passwordWhere: "User Settings → My Account → Change Password",
            extra: ["Two-factor: SMS backup removed (keep the authenticator app)"],
            sessions: ["User Settings → Devices → Log out all known devices (changing the password already logs out most)"],
            site: "discord.com"),
        "instagram": Platform(key: "instagram", label: "Instagram", monogram: "Ig", mailbox: false, vault: "social",
            emailWhere: "Accounts Center → Personal details → Contact info",
            passwordWhere: "Accounts Center → Password and security → Change password",
            extra: ["Facebook isn't in the same Accounts Center (or it's locked too), so \"Log in with Facebook\" can't get in",
                    "Passkeys deleted (Accounts Center → Password and security → Passkeys)"],
            sessions: ["Accounts Center → Password and security → Where you're logged in → log out all",
                       "Threads uses the same login: logged out of Threads too"],
            site: "instagram.com"),
        "linkedin": Platform(key: "linkedin", label: "LinkedIn", monogram: "in", mailbox: false, vault: "social",
            emailWhere: "Settings → Sign in & security → Email addresses / Phone numbers",
            passwordWhere: "Settings → Sign in & security → Change password (tick \"require all devices to sign in again\")",
            extra: ["Sign in with Google / Apple unlinked, passkeys deleted"],
            sessions: ["Settings → Sign in & security → Where you're signed in → Sign out of all sessions"],
            site: "linkedin.com"),
        "tiktok": Platform(key: "tiktok", label: "TikTok", monogram: "Tk", mailbox: false, vault: "social",
            emailWhere: "Settings and privacy → Account → Account information",
            passwordWhere: "Settings and privacy → Account → Password (it sends a code to Proton)",
            extra: ["If the account was made with Apple or Google sign-in: unlinked (Account → Account information)",
                    "Passkeys deleted"],
            sessions: ["Settings and privacy → Security → Manage devices → remove every device"],
            site: "tiktok.com"),
        "reddit": Platform(key: "reddit", label: "Reddit", monogram: "R", mailbox: false, vault: "social",
            emailWhere: "Settings → Account → Email address (and Phone number → Remove, if there is one)",
            passwordWhere: "Settings → Account → Change password",
            extra: ["\"Continue with Google / Apple\" unlinked, so only the password signs in (Settings → Account → Connected accounts)"],
            sessions: ["If the change-password page offers \"log out of all other sessions\", ticked",
                       "Logged out of the Reddit app on iPhone and iPad"],
            site: "reddit.com"),
        "x": Platform(key: "x", label: "X", monogram: "X", mailbox: false, vault: "social",
            emailWhere: "Settings and privacy → Your account → Account information → Email / Phone",
            passwordWhere: "Settings and privacy → Your account → Change your password",
            extra: ["Two-factor: text message turned off (keep the authentication app)",
                    "Sign in with Google / Apple unlinked (Security and account access → Connected accounts)"],
            sessions: ["Settings and privacy → Security and account access → Apps and sessions → Sessions → Log out all other sessions"],
            site: "x.com"),
        "proton": Platform(key: "proton", label: "Proton Mail", monogram: "P", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "Settings → Account and password → Change password", extra: [],
            sessions: ["Settings → Security and privacy → Session management → Revoke all other sessions",
                       "Signed out of the Proton Mail app on iPhone and iPad"],
            site: "proton.me"),
        "gmail": Platform(key: "gmail", label: "Gmail", monogram: "G", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "myaccount.google.com › Security › Password", extra: [],
            sessions: ["myaccount.google.com › Security › Your devices › sign out of every other device",
                       "Signed out of Gmail on iPhone and iPad"],
            site: "google.com"),
        "outlook": Platform(key: "outlook", label: "Outlook", monogram: "O", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "account.microsoft.com › Security › Change password", extra: [],
            sessions: ["account.microsoft.com › Security › Sign out everywhere",
                       "Signed out of Outlook on iPhone and iPad"],
            site: "outlook.com"),
        "icloud": Platform(key: "icloud", label: "iCloud Mail", monogram: "i", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "account.apple.com › Sign-In and Security › Password", extra: [],
            sessions: ["account.apple.com › Devices › remove every device you don't use"],
            site: "icloud.com"),
        "mail": Platform(key: "mail", label: "Mailbox", monogram: "@", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "the mailbox's change-password page", extra: [],
            sessions: ["Logged out of every other device in the mailbox's settings"],
            site: ""),
        "tuta": Platform(key: "tuta", label: "Tuta", monogram: "Tu", mailbox: true, vault: "social",
            emailWhere: "", passwordWhere: "Tuta: Settings → Login → Password", extra: [],
            sessions: ["Tuta: Settings → Login → Active sessions → close all other sessions",
                       "Signed out of the Tuta app on iPhone and iPad"],
            site: "tuta.com"),
    ]

    /// The service behind an account: a second Proton mailbox ("proton2") is still Proton.
    static func forAccount(_ key: String, _ info: AccountInfo?) -> Platform {
        if let p = info?.provider, let known = all[p] { return known }
        if info?.role == "mailbox", all[key] == nil { return all["mail"]! }
        let base = of(key)
        if all[key] == nil, let label = info?.label, !label.isEmpty { return base.relabeled(label) }
        return base
    }

    /// The same checklists under a name you typed (e.g. "Snapchat").
    func relabeled(_ name: String) -> Platform {
        Platform(key: key, label: name, monogram: String(name.prefix(1)).uppercased(), mailbox: mailbox, vault: vault,
                 emailWhere: emailWhere, passwordWhere: passwordWhere, extra: extra, sessions: sessions, site: site)
    }

    /// "Snapchat" -> "snapchat", "Blue Sky!" -> "blue-sky": the short name the vault files use.
    static func keyFor(_ name: String) -> String {
        let lowered = name.lowercased().map { ($0.isLetter && $0.isASCII) || $0.isNumber ? $0 : "-" }
        let collapsed = String(lowered).split(separator: "-").joined(separator: "-")
        return String(collapsed.prefix(30))
    }

    static let suggestions = ["Snapchat", "Facebook", "YouTube", "Threads", "Bluesky", "Twitch", "Pinterest", "Tumblr"]

    static func isMailbox(_ key: String, _ info: AccountInfo?) -> Bool {
        if let r = info?.role { return r == "mailbox" }
        return all[key]?.mailbox ?? false
    }

    static func of(_ key: String) -> Platform {
        all[key] ?? Platform(key: key, label: key.prefix(1).uppercased() + key.dropFirst(),
                             monogram: String(key.prefix(1)).uppercased(), mailbox: false, vault: "social",
                             emailWhere: "the account's settings", passwordWhere: "the account's change-password page",
                             extra: [], sessions: ["Logged out of every other device in the account's settings"], site: "")
    }

    var loginLabel: String {
        key == "proton" ? "Proton address" : key == "tuta" ? "Tuta address" : "Username or login email"
    }
    var loginPlaceholder: String {
        key == "proton" ? "you@proton.me" : key == "tuta" ? "you@tuta.com" : "So you know which account it is"
    }

    func prepItems(mailbox: String) -> [CheckItem] {
        if key == "tuta" {
            return [
                CheckItem("Proton's recovery email is this Tuta address, and you clicked the confirmation Proton sent here",
                          "Proton: Settings → Account and password → Recovery"),
                CheckItem("Tuta's recovery code is sealed in the backup vault",
                          "Lost it? Tuta: Settings → Login → Recovery code makes a new one"),
                CheckItem("Tuta has no other email or phone that could reset it"),
                CheckItem("Proton and all the social accounts are already locked", "Tuta goes last"),
                CheckItem("The change-password page is open", passwordWhere),
            ]
        }
        if self.mailbox && key == "proton" {
            return [
                CheckItem("Accounts using this mailbox are locked first",
                          "Once the mailbox is locked, you can't read its emails"),
                CheckItem("Recovery email is your Tuta address, confirmed",
                          "Settings › Account and password › Recovery"),
                CheckItem("Recovery phone is off and empty", "Settings › Account and password › Recovery"),
                CheckItem("Recovery phrase is off, or sealed", "Seal it from the account's ⋯ menu"),
                CheckItem("Device-based recovery is off", "Settings › Recovery"),
                CheckItem("The change-password page is open", passwordWhere),
            ]
        }
        if self.mailbox {
            return [
                CheckItem("Accounts using this mailbox are locked first",
                          "Once the mailbox is locked, you can't read its emails"),
                CheckItem("Recovery email is your Tuta address, or removed",
                          key == "gmail" ? "Locking a Google account also locks YouTube, Drive and the rest" : ""),
                CheckItem("Recovery phone is removed"),
                CheckItem("Passkeys, app passwords and phone sign-in are removed"),
                CheckItem("Backup codes are sealed or deleted", "Seal them from the account's ⋯ menu"),
                CheckItem("The change-password page is open", passwordWhere),
            ]
        }
        return [CheckItem("Login email is \(mailbox), other emails removed", emailWhere),
                CheckItem("Phone number removed. If two-factor used SMS or WhatsApp, it now uses an authenticator app", emailWhere)]
            + extra.map { CheckItem($0) }
            + [CheckItem("The change-password page is open", passwordWhere)]
    }

    var signUpWhere: String {
        switch key {
        case "proton": return "proton.me/mail → Create a free account"
        case "tuta": return "app.tuta.com → Sign up → Free"
        case "gmail": return "accounts.google.com/signup"
        case "outlook": return "signup.live.com"
        default: return "the provider's sign-up page"
        }
    }

    /// Making a brand-new mailbox whose password Askesis makes and seals first.
    var signUpItems: [CheckItem] {
        var items = [CheckItem("The sign-up page is open", signUpWhere),
                     CheckItem("You've picked the address", "If you know it already, type it on the previous step")]
        if key == "tuta" {
            items.append(CheckItem("Ready to copy the recovery code Tuta shows after sign-up", "Askesis seals it right after"))
        } else {
            items.append(CheckItem("Recovery email and phone left empty for now",
                                   key == "proton" ? "Tuta becomes the recovery email later" : "Add Tuta as the recovery email later, or nothing"))
        }
        if key == "proton" || key == "gmail" || key == "outlook" {
            items.append(CheckItem("If it asks to verify you're human by email or SMS, that's fine", "It isn't saved as a recovery method"))
        }
        return items
    }

    /// Signing out of a mailbox that was set up with a sealed password, once its accounts are locked.
    func finishItems(mailbox: String) -> [CheckItem] {
        Array(prepItems(mailbox: mailbox).dropLast()) + logoutItems
    }

    var logoutItems: [CheckItem] {
        sessions.map { CheckItem($0) }
            + (mailbox ? [] : [
                CheckItem("Logged out of the app on iPhone and iPad, and the saved profile removed",
                          "On the login screen: ⋯ or \"Remove account from this device\""),
                CheckItem("Tested: \"Forgot password?\" only offers the Proton address", "Just look; don't finish it"),
            ])
            + [CheckItem("New password isn't saved in your browser or Passwords",
                         "If it was, search for the site there and delete it")]
    }
}
