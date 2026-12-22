// Askesis: how a new password is kept. Sealed (by a date, a puzzle, or both) or saved plainly (Mac + iCloud).

import SwiftUI

/// The choices for one password. `days(...)` turns the puzzle length into what the engine expects.
struct SealChoice: Equatable {
    var seal = true
    var method = "both"   // "drand" (a date), "puzzle", or "both"
    var date = Date().addingTimeInterval(7 * 86400)
    var puzzleDays: Double = 60

    var usesDate: Bool { method != "puzzle" }
    var usesPuzzle: Bool { method != "drand" }
    /// Days from now until the date, rounded up: a backup puzzle can't be shorter.
    var dateDays: Double { max(1, ceil(date.timeIntervalSinceNow / 86400)) }

    var body: [String: Any] {
        var b: [String: Any] = ["method": method]
        if usesDate { b["until"] = untilString(date) }
        if usesPuzzle { b["puzzle_days"] = method == "both" ? max(puzzleDays, dateDays) : puzzleDays }
        return b
    }

    /// "Until Mon 21 Dec", "After 30 days of computing", "Until Mon 21 Dec, puzzle as backup".
    var summary: String {
        guard seal else { return "Encrypted on this Mac and in iCloud, not sealed" }
        switch method {
        case "drand": return "Until \(Words.shortDate(date))"
        case "puzzle": return "A \(Int(puzzleDays))-day puzzle"
        default: return "Until \(Words.shortDate(date)), with a \(Int(max(puzzleDays, dateDays)))-day backup puzzle"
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
                                     : "Saved on this Mac, in Documents and in iCloud Drive. You can copy it any time, but never see it.")
                }
            }
        }
        if choice.seal {
            Section {
                Picker("Opens", selection: $choice.method.animation(.smooth(duration: 0.2))) {
                    Text("On a Date").tag("drand")
                    Text("After a Puzzle").tag("puzzle")
                    Text("On a Date, with Puzzle Backup").tag("both")
                }
                if choice.usesDate {
                    DurationPicker(date: $choice.date, start: 0)
                }
                if choice.usesPuzzle {
                    Stepper(value: $choice.puzzleDays, in: (choice.method == "both" ? choice.dateDays : 1)...1825, step: 1) {
                        LabeledContent(choice.method == "both" ? "Backup Puzzle" : "Puzzle", value: "\(Int(choice.puzzleDays)) days")
                    }
                }
            } footer: {
                Text(explanation)
            }
            .onChange(of: choice.date) { _, _ in keepPuzzleLongEnough() }
            .onChange(of: choice.method) { _, _ in keepPuzzleLongEnough() }
            .onAppear { keepPuzzleLongEnough() }
        }
    }

    private var explanation: String {
        switch choice.method {
        case "drand": return "Opens on the date from anywhere, even if this Mac is gone. There's no backup way in, so the date has to work."
        case "puzzle": return "Opens once this Mac has computed for about that long, after you start unlocking. Time asleep or switched off doesn't count."
        default: return "Opens on the date. The puzzle is a backup way in if the date service ever stops working."
        }
    }

    private func keepPuzzleLongEnough() {
        if choice.method == "both" && choice.puzzleDays < choice.dateDays { choice.puzzleDays = max(60, choice.dateDays * 2) }
    }
}
