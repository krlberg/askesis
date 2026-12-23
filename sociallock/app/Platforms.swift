// Askesis: the sites it knows, and where each one keeps its change-password page.

import Foundation

struct Platform {
    let key: String
    let label: String
    let monogram: String
    let mailbox: Bool
    let vault: String
    let passwordWhere: String
    let site: String

    static let socialOrder = ["discord", "instagram", "linkedin", "tiktok", "reddit", "x"]
    static let order = socialOrder + ["proton"]
    static let mailProviders = ["proton", "tuta", "gmail", "outlook", "icloud", "mail"]

    static let all: [String: Platform] = [
        "discord": Platform(key: "discord", label: "Discord", monogram: "D", mailbox: false, vault: "social",
            passwordWhere: "User Settings → My Account → Change Password", site: "discord.com"),
        "instagram": Platform(key: "instagram", label: "Instagram", monogram: "Ig", mailbox: false, vault: "social",
            passwordWhere: "Accounts Center → Password and security → Change password", site: "instagram.com"),
        "linkedin": Platform(key: "linkedin", label: "LinkedIn", monogram: "in", mailbox: false, vault: "social",
            passwordWhere: "Settings → Sign in & security → Change password (tick \"require all devices to sign in again\")", site: "linkedin.com"),
        "tiktok": Platform(key: "tiktok", label: "TikTok", monogram: "Tk", mailbox: false, vault: "social",
            passwordWhere: "Settings and privacy → Account → Password (it sends a code by email)", site: "tiktok.com"),
        "reddit": Platform(key: "reddit", label: "Reddit", monogram: "R", mailbox: false, vault: "social",
            passwordWhere: "Settings → Account → Change password", site: "reddit.com"),
        "x": Platform(key: "x", label: "X", monogram: "X", mailbox: false, vault: "social",
            passwordWhere: "Settings and privacy → Your account → Change your password", site: "x.com"),
        "proton": Platform(key: "proton", label: "Proton Mail", monogram: "P", mailbox: true, vault: "social",
            passwordWhere: "Settings → Account and password → Change password", site: "proton.me"),
        "gmail": Platform(key: "gmail", label: "Gmail", monogram: "G", mailbox: true, vault: "social",
            passwordWhere: "myaccount.google.com › Security › Password", site: "google.com"),
        "outlook": Platform(key: "outlook", label: "Outlook", monogram: "O", mailbox: true, vault: "social",
            passwordWhere: "account.microsoft.com › Security › Change password", site: "outlook.com"),
        "icloud": Platform(key: "icloud", label: "iCloud Mail", monogram: "i", mailbox: true, vault: "social",
            passwordWhere: "account.apple.com › Sign-In and Security › Password", site: "icloud.com"),
        "mail": Platform(key: "mail", label: "Mailbox", monogram: "@", mailbox: true, vault: "social",
            passwordWhere: "the mailbox's change-password page", site: ""),
        "tuta": Platform(key: "tuta", label: "Tuta", monogram: "Tu", mailbox: true, vault: "social",
            passwordWhere: "Tuta: Settings → Login → Password", site: "tuta.com"),
    ]

    /// The service behind an account: a second Proton mailbox ("proton2") is still Proton.
    static func forAccount(_ key: String, _ info: AccountInfo?) -> Platform {
        if let p = info?.provider, let known = all[p] { return known }
        if info?.role == "mailbox", all[key] == nil { return all["mail"]! }
        let base = of(key)
        if all[key] == nil, let label = info?.label, !label.isEmpty { return base.relabeled(label) }
        return base
    }

    /// The same site under a name you typed (e.g. "Snapchat").
    func relabeled(_ name: String) -> Platform {
        Platform(key: key, label: name, monogram: String(name.prefix(1)).uppercased(), mailbox: mailbox, vault: vault,
                 passwordWhere: passwordWhere, site: site)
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
                             passwordWhere: "the account's change-password page", site: "")
    }
}
