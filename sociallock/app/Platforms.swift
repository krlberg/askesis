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
    var look: String?  // drawn like this one: a second account on a site that has a drawing
    var icon: String?  // picked by the user: "mark:<name>#RRGGBB", "mark:<name>", "color:#RRGGBB", or an emoji from 1.9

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
        let icon = info?.icon.flatMap { $0.isEmpty ? nil : $0 }
        if let p = info?.provider, let known = all[p] {
            var out = known; out.icon = icon; return out
        }
        if info?.role == "mailbox", all[key] == nil {
            var out = all["mail"]!; out.icon = icon; return out
        }
        let base = of(key), site = info?.site ?? ""
        let label = info?.label ?? ""
        if label.isEmpty && (site.isEmpty || site == base.site) {
            var out = base; out.icon = icon; return out
        }
        return base.named(label.isEmpty ? base.label : label, site: site, icon: icon)
    }

    /// The same one under the name and address you gave it.
    func named(_ name: String, site address: String, icon customIcon: String? = nil) -> Platform {
        let known = Self.all.values.first { !$0.site.isEmpty && $0.site == address }
        return Platform(key: key, label: name, monogram: String(name.prefix(1)).uppercased(), mailbox: mailbox, vault: vault,
                        passwordWhere: known?.passwordWhere ?? passwordWhere, site: address.isEmpty ? site : address,
                        look: known?.key, icon: customIcon ?? icon)
    }

    /// "https://www.Forum.example.com/login?x=1" -> "forum.example.com". Empty if it isn't an address.
    static func host(_ typed: String) -> String {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty, let h = URLComponents(string: t.contains("://") ? t : "https://" + t)?.host, h.contains("."), h.count <= 200,
              !h.hasPrefix("."), !h.hasSuffix(".") else { return "" }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// "forum.example.co.uk" -> "Forum", "linear.app" -> "Linear": a first guess at a name.
    static func nameFor(_ host: String) -> String {
        let first = host.split(separator: ".").first.map(String.init) ?? ""
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    var url: URL? { site.isEmpty ? nil : URL(string: "https://" + site) }

    /// "Snapchat" -> "snapchat", "Blue Sky!" -> "blue-sky", "Привет" -> "privet": the short name the vault files use.
    static func keyFor(_ name: String) -> String? {
        let latin = (name.applyingTransform(.toLatin, reverse: false) ?? name).folding(options: .diacriticInsensitive, locale: nil).lowercased()
        let parts = String(latin.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }).split(separator: "-")
        let key = parts.joined(separator: "-").replacingOccurrences(of: "-archived-", with: "-archive-")  // (that word marks old vaults)
        let short = String(key.prefix(28)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return short.isEmpty ? nil : short
    }

    static let suggestions = [("Snapchat", "snapchat.com"), ("Facebook", "facebook.com"), ("YouTube", "youtube.com"), ("Threads", "threads.net"),
                              ("Bluesky", "bsky.app"), ("Twitch", "twitch.tv"), ("Pinterest", "pinterest.com"), ("Netflix", "netflix.com")]

    static func isMailbox(_ key: String, _ info: AccountInfo?) -> Bool {
        if let r = info?.role { return r == "mailbox" }
        return all[key]?.mailbox ?? false
    }

    static func of(_ key: String) -> Platform {
        all[key] ?? Platform(key: key, label: key.prefix(1).uppercased() + key.dropFirst(),
                             monogram: String(key.prefix(1)).uppercased(), mailbox: false, vault: "social",
                             passwordWhere: "usually Settings → Security → Password", site: "")
    }
}
