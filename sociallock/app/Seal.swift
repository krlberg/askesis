// Askesis: how a new password is kept. Sealed (by a date, always with a backup puzzle, or by a puzzle only) or saved plainly (Mac + iCloud).

import SwiftUI

/// The choices for one password.
struct SealChoice: Equatable {
    /// "1 day of computing", "7 days of computing".
    var computing: String { "about \(Int(puzzleDays)) day\(puzzleDays == 1 ? "" : "s") of computing" }
    var seal = true
    var method = "both"   // "both" (a date, with a backup puzzle as long as the lock) or "puzzle" (no date)
    var date = Date().addingTimeInterval(7 * 86400)
    private var ownPuzzle: Double?  // nil: as long as the lock

    /// How long the puzzle takes. A backup puzzle is as long as the lock; a puzzle on its own, what you picked.
    var puzzleDays: Double {
        get { method == "puzzle" ? ownPuzzle ?? dateDays : dateDays }
        set { ownPuzzle = newValue == dateDays ? nil : newValue }
    }

    var usesDate: Bool { method != "puzzle" }
    var usesPuzzle: Bool { true }
    /// Days from now until the date, rounded up.
    var dateDays: Double { max(1, ceil(date.timeIntervalSinceNow / 86400)) }

    var body: [String: Any] {
        var b: [String: Any] = ["method": method]
        if usesDate { b["until"] = untilString(date) }
        if usesPuzzle { b["puzzle_days"] = puzzleDays }
        return b
    }

    /// Under the big lock, once it's shut.
    var lockedText: String { SealWords.locked(until: usesDate ? date : nil, puzzle: puzzleDays * 86400) }

    /// "Until Mon 21 Dec", "After 30 days of computing", "Until Mon 21 Dec, puzzle as backup".
    var summary: String {
        guard seal else { return "Encrypted on this Mac and in iCloud, not sealed" }
        switch method {
        case "puzzle": return "A \(Int(puzzleDays))-day puzzle"
        default: return "Until \(Words.shortDate(date)), with a \(Int(puzzleDays))-day backup puzzle"
        }
    }
}

/// The seal choice as Form sections: a switch, how it opens, until when, and the puzzle length.
struct SealOptions: View {
    @Binding var choice: SealChoice
    var allowUnsealed = true

    var body: some View {
        if allowUnsealed {
            Section {
                Toggle(isOn: $choice.seal.animation(.smooth(duration: 0.2))) {
                    Text("Seal Password")
                    Text(choice.seal ? "Nobody can open it early, not even you."
                                     : "You can copy it any time, but never see it.")
                }
            }
        }
        if choice.seal {
            Section {
                PencilPicker(title: "Opens", selection: $choice.method.animation(.smooth(duration: 0.2)),
                             options: [("both", "On a Date"), ("puzzle", "After a Puzzle Only")])
                if choice.usesDate {
                    DurationPicker(date: $choice.date, start: 0)
                } else {
                    PencilStepper(title: "Puzzle", value: $choice.puzzleDays, range: 1...1825) { $0 == 1 ? "1 day" : "\(Int($0)) days" }
                }
            } footer: {
                Text(explanation)
            }
        }
    }

    private var explanation: String {
        switch choice.method {
        case "puzzle": return "That much computing, once you start unlocking. Sleep doesn't count. No date service."
        default: return "A puzzle as long as the lock is kept too, in case the date service ever stops."
        }
    }
}
