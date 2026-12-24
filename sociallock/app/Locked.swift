// Askesis: "Locked Now", the same list on the Mac, iPhone and iPad tabs. What's locked, until when, and what seals it.

import SwiftUI

/// A lock another tool holds (see others.py). Askesis only shows it.
struct OtherLock: Decodable, Identifiable {
    var id: String
    var name: String
    var text: String
    var on: Bool?  // nil: this Mac can't tell
    var since: Double?
    var puzzle: Double?  // seconds of computing
    var progress: Double?
}

enum SealWords {
    /// "Sealed until Fri, Jan 1 at 10:00. Backup puzzle: 3 days."
    static func line(method: String?, until: Date?, puzzle: Double?, progress: Double? = nil, solving: Bool = false) -> String {
        let work = puzzle.map { Words.length($0) }
        let end = until.map { Words.when($0) } ?? ""
        switch method {
        case "drand": return "Sealed until \(end). No puzzle."
        case "both": return "Sealed until \(end)." + (work.map { " Backup puzzle: \($0)." } ?? "")
        case "puzzle":
            let done = Int((progress ?? 0) * 100)
            return "Sealed by a puzzle" + (work.map { ": \($0) of computing" } ?? "") + (solving ? ", \(done)% done." : (progress ?? 0) > 0 ? ", paused at \(done)%." : ", not started.")
        default: return "Until \(end). A timer, no puzzle."
        }
    }
}

struct OtherLockRow: View {
    let lock: OtherLock

    var body: some View {
        LabeledContent {
            HStack(spacing: 7) {
                if lock.on == false {
                    Text("Not running").foregroundStyle(Ink.red)
                } else {
                    MarkView(mark: .lock, size: 15)
                    Text(lock.puzzle == nil ? "Locked" : "Until solved").foregroundStyle(Ink.soft).highlighted(seed: 31)
                }
            }
        } label: {
            Text(lock.name)
            if !lock.text.isEmpty { Text(lock.text) }
            if let line { Text(line) }
        }
        .help("Askesis shows this lock, but can't change it.")
    }

    private var line: String? {
        let seal = lock.puzzle.map { SealWords.line(method: "puzzle", until: nil, puzzle: $0, progress: lock.progress) }
        let since = lock.since.map { "Since \(Words.shortDate(Date(timeIntervalSince1970: $0)))." }
        let all = [seal, since].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }
}
