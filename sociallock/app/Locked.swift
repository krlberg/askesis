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
        default: return "Until \(end). A timer, no puzzle."
        }
    }
}

struct OtherLockRow: View {
    let lock: OtherLock
    var drawn = false  // with a drawing in front, like the rows around it
    let act: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 13) {
                if drawn { MarkView(mark: .lock, size: 27) }
                row
            }
            if lock.can_solve == true, let done = lock.progress, done < 1 {
                UnlockPanel(progress: done, solving: lock.solving == true, timer: lock.timer, act: act).padding(.leading, drawn ? 40 : 0)
            }
        }
    }

    private var solved: Bool { (lock.progress ?? 0) >= 1 }

    private var row: some View {
        LabeledContent {
            HStack(spacing: 7) {
                if lock.on == false { Text("Not running").foregroundStyle(Ink.red) }
                if lock.can_solve == true, lock.progress == nil {
                    StartUnlocking(length: lock.puzzle ?? 0, act: act)
                } else if lock.on != false {
                    MarkView(mark: .lock, size: 15)
                    Text(solved ? "Solved" : lock.puzzle == nil ? "Locked" : "Until solved").foregroundStyle(Ink.soft).highlighted(seed: 31)
                }
            }
        } label: {
            Text(lock.name)
            if !lock.text.isEmpty { Text(lock.text) }
            if let line { Text(line) }
        }
        .help(solved ? "Open it with the tool that made it. That's quick now." : "Another tool holds this lock. Askesis can't change it.")
    }

    private var line: String? {
        let seal = lock.puzzle.map { SealWords.line(method: "puzzle", until: nil, puzzle: $0, progress: lock.progress, solving: lock.solving == true) + (solved ? " Open it with the tool that made it." : "") }
        let since = lock.since.map { "Since \(Words.shortDate(Date(timeIntervalSince1970: $0)))." }
        let all = [seal, since].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }
}
