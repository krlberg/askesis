// Askesis: "Locked Now", the same list on the Mac, iPhone and iPad tabs. What's locked, until when, and what seals it.

import SwiftUI

/// A lock another tool holds (see others.py). Askesis shows it, and can work on its puzzle.
struct OtherLock: Decodable, Identifiable {
    var id: String
    var name: String
    var text: String
    var on: Bool?  // nil: this Mac can't tell
    var since: Double?
    var puzzle: Double?  // seconds of computing
    var progress: Double?
    var can_solve: Bool?
    var solving: Bool?
    var timer: PuzzleTimer?
}

enum SealWords {
    /// "Until Friday, January 1 at 10:00." or "Puzzle locked: 3 days."
    static func locked(until: Date?, puzzle: Double) -> String {
        until.map { "Until \(Words.when($0, year: true))." } ?? line(method: "puzzle", until: nil, puzzle: puzzle)
    }

    /// What you're about to lock, by name: "Blocks YouTube, Reddit and example.com." Empty if there's nothing to say.
    static func blocks(_ names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        let most = 40
        return "Blocks " + Words.list(names.count > most ? names.prefix(most - 1) + ["\(names.count - most + 1) more"] : names) + ".\n\n"
    }

    /// "Since Mon, Dec 14."
    static func since(_ start: Double?) -> String? { start.map { "Since \(Words.shortDate(Date(timeIntervalSince1970: $0)))." } }

    /// "Sealed until Fri, Jan 1 at 10:00. Backup puzzle: 3 days."
    static func line(method: String?, until: Date?, puzzle: Double?, progress: Double? = nil, solving: Bool = false) -> String {
        let work = puzzle.map { Words.length($0) }
        let end = until.map { Words.when($0) } ?? ""
        switch method {
        case "drand": return "Sealed until \(end). No puzzle."
        case "both": return "Sealed until \(end)." + (work.map { " Backup puzzle: \($0)." } ?? "")
        case "puzzle":
            let done = Int((progress ?? 0) * 100)
            if (progress ?? 0) >= 1 { return "Its puzzle is solved." }
            return "Puzzle locked" + (work.map { ": \($0)" } ?? "") + (solving ? ", \(done)% done." : progress != nil ? ", paused at \(done)%." : ".")
        default: return "Until \(end). Just a timer."
        }
    }
}

/// One lock in the list, whatever holds it: a drawing, what it is, what seals it and since when. Then what you can do, and ⋯.
/// Once its puzzle is being worked on, the timer goes underneath.
struct LockedRow<End: View, Items: View, Panel: View>: View {
    let name: String
    let text: String
    let line: String
    var tile: Platform?  // a padlock if there's none
    @ViewBuilder let end: () -> End
    @ViewBuilder let items: () -> Items
    @ViewBuilder let panel: () -> Panel

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 13) {
                if let tile { PlatformTile(platform: tile, size: 27) } else { MarkView(mark: .lock, size: 27) }
                LabeledContent {
                    HStack(spacing: 10) {
                        end()
                        if Items.self != EmptyView.self { MoreButton(name: name, items: items) }
                    }
                } label: {
                    Text(name)
                    if !text.isEmpty { Text(text) }
                    if !line.isEmpty { Text(line) }
                }
            }
            panel().padding(.leading, 40)
        }
        .contextMenu { items() }
    }
}

struct OtherLockRow: View {
    let lock: OtherLock
    let act: (String) -> Void

    var body: some View {
        LockedRow(name: lock.name, text: lock.text, line: line) {
            HStack(spacing: 7) {
                if lock.on == false { Text("Not running").foregroundStyle(Ink.red) }
                if lock.can_solve == true, lock.progress == nil {
                    StartUnlocking(length: lock.puzzle ?? 0, act: act)
                } else if lock.on != false {
                    MarkView(mark: .lock, size: 15)
                    Text(solved ? "Solved" : lock.puzzle == nil ? "Locked" : "Until solved").foregroundStyle(Ink.soft).highlighted(seed: 31)
                }
            }
        } items: {
            MoreNote("Another tool holds this lock.\nAskesis can't make it longer.")
        } panel: {
            if lock.can_solve == true, let done = lock.progress, done < 1 {
                UnlockPanel(progress: done, solving: lock.solving == true, timer: lock.timer, act: act)
            }
        }
        .help(solved ? "Open it with the tool that made it. That's quick now." : "Another tool holds this lock. Askesis can't change it.")
    }

    private var solved: Bool { (lock.progress ?? 0) >= 1 }

    private var line: String {
        let seal = lock.puzzle.map { SealWords.line(method: "puzzle", until: nil, puzzle: $0, progress: lock.progress, solving: lock.solving == true) + (solved ? " Open it with the tool that made it." : "") }
        return [seal, SealWords.since(lock.since)].compactMap { $0 }.joined(separator: " ")
    }
}
