// Askesis: the shapes of what the engine reports (see ui.py `status`).

import Foundation

struct AccountInfo: Decodable, Hashable {
    var login = ""
    var site = ""
    var passwords = 0
    var other = 0
    var confirmed = false
    var lockedAt: Date?
    var role: String?
    var mailbox: String?
    var provider: String?
    var label: String?
    var icon: String?
    var hidden = false       // you took it off the list; what's kept for it is still there
    var stage: String?
    var vault: String?       // its own vault (own-<account>), if it has its own date
    var unlockTs: Double?    // that vault's date (an estimate for a puzzle)
    var plain: String?       // "pending" / "saved" / "unconfirmed": a password saved as a plain file (Mac + iCloud), not sealed
    var method: String?      // its own vault's seal: "drand", "puzzle" or "both"
    var puzzleProgress: Double?
    var isOpen: Bool?
    var plainOlder = 0       // older plain passwords kept (after making a new one)
    var solving = false      // this Mac is working on its puzzle right now
    var puzzleDays: Double?
    var timer: PuzzleTimer?  // how long it has worked on it
    var note = false         // its recovery phrase or backup codes are saved (encrypted, not sealed)

    enum CodingKeys: String, CodingKey {
        case login, site, passwords, other, confirmed, locked_at, role, mailbox, provider, label, icon, hidden, stage, vault, unlock_ts
        case plain, method, puzzle_progress, is_open, plain_older, solving, puzzle_days, note, timer
    }

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        login = try c.decodeIfPresent(String.self, forKey: .login) ?? ""
        site = try c.decodeIfPresent(String.self, forKey: .site) ?? ""
        passwords = try c.decodeIfPresent(Int.self, forKey: .passwords) ?? 0
        other = try c.decodeIfPresent(Int.self, forKey: .other) ?? 0
        confirmed = try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false
        lockedAt = parseLocalISO(try c.decodeIfPresent(String.self, forKey: .locked_at) ?? "")
        role = try c.decodeIfPresent(String.self, forKey: .role)
        mailbox = try c.decodeIfPresent(String.self, forKey: .mailbox)
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        hidden = try c.decodeIfPresent(String.self, forKey: .hidden) != nil
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        vault = try c.decodeIfPresent(String.self, forKey: .vault)
        unlockTs = try c.decodeIfPresent(Double.self, forKey: .unlock_ts)
        plain = try c.decodeIfPresent(String.self, forKey: .plain)
        method = try c.decodeIfPresent(String.self, forKey: .method)
        puzzleProgress = try c.decodeIfPresent(Double.self, forKey: .puzzle_progress)
        isOpen = try c.decodeIfPresent(Bool.self, forKey: .is_open)
        plainOlder = try c.decodeIfPresent(Int.self, forKey: .plain_older) ?? 0
        solving = try c.decodeIfPresent(Bool.self, forKey: .solving) ?? false
        note = try c.decodeIfPresent(Bool.self, forKey: .note) ?? false
        puzzleDays = try c.decodeIfPresent(Double.self, forKey: .puzzle_days)
        timer = try c.decodeIfPresent(PuzzleTimer.self, forKey: .timer)
    }

    /// Saved plainly (not sealed), and nothing sealed for it.
    var savedOnly: Bool { plain != nil && passwords == 0 }

    var unlockDate: Date? { unlockTs.map { Date(timeIntervalSince1970: $0) } }

    enum State { case locked, signedIn, saved, check, todo }
    var state: State {
        if confirmed { return stage == "signed-in" ? .signedIn : .locked }
        if passwords > 0 { return .check }
        // Saved plainly ("pending" too: after a cancel or crash it still holds a password, so keep Copy)
        if plain != nil { return stage == "signed-in" ? .signedIn : .saved }
        return .todo
    }
}

/// "2026-12-14T09:30:00" in local time (what the engine writes).
func parseLocalISO(_ s: String) -> Date? {
    s.isEmpty ? nil : localISO.date(from: s)
}
private let localISO: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f
}()

struct CopyInfo: Decodable, Hashable, Identifiable {
    var path: String
    var state: String
    var icloud: String?
    var id: String { path }
    var isGood: Bool { state == "up to date" }
    var place: String { copyPlace(path) }
}

struct VaultInfo: Decodable, Hashable {
    var exists: Bool = false
    var name: String = ""
    var unlockTs: Double = 0
    var createdTs: Double?
    var unlockAt: String = ""
    var accounts: [String: AccountInfo] = [:]
    var copies: [CopyInfo] = []
    var previous: Bool = false
    var pendingRelock: [String] = []
    var puzzleDays: Double?
    var method = "both"
    var puzzleProgress: Double?
    var solving = false
    var open = false

    enum CodingKeys: String, CodingKey {
        case exists, name, accounts, copies, previous
        case unlockTs = "unlock_ts", createdTs = "created_ts", unlockAt = "unlock_at"
        case pendingRelock = "pending_relock", puzzleDays = "puzzle_days", method, solving, open
        case puzzleProgress = "puzzle_progress"
    }

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? false
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        unlockTs = try c.decodeIfPresent(Double.self, forKey: .unlockTs) ?? 0
        createdTs = try c.decodeIfPresent(Double.self, forKey: .createdTs)
        unlockAt = try c.decodeIfPresent(String.self, forKey: .unlockAt) ?? ""
        accounts = try c.decodeIfPresent([String: AccountInfo].self, forKey: .accounts) ?? [:]
        copies = try c.decodeIfPresent([CopyInfo].self, forKey: .copies) ?? []
        previous = try c.decodeIfPresent(Bool.self, forKey: .previous) ?? false
        pendingRelock = try c.decodeIfPresent([String].self, forKey: .pendingRelock) ?? []
        puzzleDays = try c.decodeIfPresent(Double.self, forKey: .puzzleDays)
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "both"
        puzzleProgress = try c.decodeIfPresent(Double.self, forKey: .puzzleProgress)
        solving = try c.decodeIfPresent(Bool.self, forKey: .solving) ?? false
        open = try c.decodeIfPresent(Bool.self, forKey: .open) ?? false
    }

    var unlockDate: Date { Date(timeIntervalSince1970: unlockTs) }
    var createdDate: Date? { createdTs.map { Date(timeIntervalSince1970: $0) } }
    func isOpen(at now: Date) -> Bool {
        exists && (method == "puzzle" ? (puzzleProgress ?? 0) >= 1 : now.timeIntervalSince1970 >= unlockTs)
    }
}

struct AppStatus: Decodable, Equatable {
    var main = VaultInfo()
    var backup: VaultInfo?
    var others: [String: VaultInfo] = [:]  // the backup vault and accounts' own vaults, by name
    var clipUntil: Double = 0
    var verified: Int?
    var protection = Protection()

    enum Keys: String, CodingKey { case vaults, clip_until, verified, protection }

    init() {}
    init(from d: Decoder) throws {
        main = try VaultInfo(from: d)
        let c = try d.container(keyedBy: Keys.self)
        let vaults = try c.decodeIfPresent([String: VaultInfo].self, forKey: .vaults) ?? [:]
        backup = vaults["backup"]
        others = vaults
        clipUntil = try c.decodeIfPresent(Double.self, forKey: .clip_until) ?? 0
        verified = try c.decodeIfPresent(Int.self, forKey: .verified)
        protection = try c.decodeIfPresent(Protection.self, forKey: .protection) ?? Protection()
    }
}

/// How saved (not sealed) passwords are protected: "none" until it's set up, then "locked" or "unlocked".
struct Protection: Decodable, Equatable {
    var state = "none"
    var readableLeft = 0          // readable password files still around
    var unchecked: [String] = []  // places macOS won't let Askesis look in
    var otherVaults = 0           // earlier setups whose passwords could be added
    enum CodingKeys: String, CodingKey { case state, readableLeft = "readable_left", unchecked, otherVaults = "other_vaults" }
}

struct OpenedSecret: Decodable, Hashable, Identifiable {
    var id: String
    var kind: String
    var confirmed: Bool?
    var newest: Bool
}

struct OpenedAccount: Decodable, Hashable, Identifiable {
    var account: String
    var login: String
    var secrets: [OpenedSecret]
    var id: String { account }
}

struct OpenedVault: Decodable { var accounts: [OpenedAccount] }

struct SealReply: Decodable {
    var entry_id: String
    var has_current: Bool
    var copies: Int
    var copies_expected: Int
    var saved: [String]?
    var expected: [String]?
}

/// "iCloud Drive", "Documents" or the folder's name.
func copyPlace(_ path: String) -> String {
    if path.contains("Mobile Documents") { return "iCloud Drive" }
    let parts = (path as NSString).pathComponents
    if let i = parts.lastIndex(of: "Askesis"), i > 0 { return parts[i - 1] }  // Documents, or an extra backup folder
    if path.contains("/Documents/") { return "Documents" }
    return (path as NSString).lastPathComponent
}

/// What the engine found when it opened every saved password in one place.
struct PasswordPlace: Decodable, Identifiable {
    var path: String; var good: Int; var total: Int; var key: Bool; var readable: Int
    var files: Int?; var uploaded: Int?; var waiting: Int?
    var id: String { path }
    var name: String { path.hasSuffix("/saved") && !path.contains("Mobile Documents") ? "This Mac" : copyPlace(path) }
    var complete: Bool { good == total && (key || total == 0) && readable == 0 }
    var words: String {
        if let waiting, waiting > 0, good < total { return "Coming from iCloud" }
        if !key && total > 0 { return "Key File Missing" }
        if readable > 0 { return "\(readable) Readable" }
        guard let files, let uploaded else { return "\(good) of \(total)" }
        return "\(good) of \(total), " + (uploaded >= files ? "Uploaded" : "Uploading")
    }
}
struct PasswordCheck: Decodable { var places: [PasswordPlace] }

struct ClipReply: Decodable { var clip_until: Double }
struct PasteReply: Decodable { var chars: Int }
struct RevealReply: Decodable { var value: String }

struct ConfirmReply: Decodable {
    var relock_done: Bool?
}

struct BackupFolders: Decodable { var folders: [String]; var connected: [String] }
