// Askesis: working on a puzzle. The button that starts it, then a timer with Pause, Stop and Reset. The same for a sealed
// password, a Mac lock and a lock another tool holds.

import SwiftUI

/// How long this Mac has worked on a puzzle, and about how long is left (see core.py `puzzle_timer`).
struct PuzzleTimer: Codable, Hashable {
    var from: Double?  // while it's running: the moment to count from
    var spent: Double
    var left: Double?
}

/// Before anything is solved: one button, which asks first.
struct StartUnlocking: View {
    let length: Double  // seconds of computing
    let act: (String) -> Void
    @State private var asking = false

    var body: some View {
        Button("Start Unlocking…") { asking = true }
            .controlSize(.small)
            .confirmationDialog("Start unlocking?", isPresented: $asking) {
                Button("Start Unlocking") { act("start") }
            } message: {
                Text(Self.message(length))
            }
    }

    static func message(_ length: Double) -> String {
        "Your Mac works on it in the background for about \(Words.length(length)) of computing. Sleep doesn't count. You can pause any time."
    }
}

/// Once it has started: how far it is, the timer, and what you can do about it.
struct UnlockPanel: View {
    let progress: Double
    let solving: Bool
    let timer: PuzzleTimer?
    let act: (String) -> Void
    @State private var asking = false

    var body: some View {
        HStack(spacing: 11) {
            PuzzleProgress(fraction: progress, solving: solving)
            VStack(alignment: .leading, spacing: 0) {
                if solving, let from = timer?.from {
                    TimelineView(.periodic(from: Date(timeIntervalSince1970: from), by: 1)) { t in clock(t.date.timeIntervalSince1970 - from) }
                } else {
                    clock(timer?.spent ?? 0)
                }
                if let left = timer?.left { Text("About \(Words.length(left)) left").font(.text(12)).foregroundStyle(Ink.soft) }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                if solving {
                    Button("Pause") { act("pause") }.help("Keeps the timer and the work so far")
                } else {
                    Button("Resume") { act("start") }
                }
                Button("Stop") { act("stop") }.disabled(!solving && (timer?.spent ?? 0) < 1)
                    .help("Sets the timer back to zero. The work so far is kept.")
                Button("Reset…") { asking = true }.help("Starts the puzzle over from the beginning")
            }
            .controlSize(.small).fixedSize()
        }
        .confirmationDialog("Start the puzzle over?", isPresented: $asking) {
            Button("Reset", role: .destructive) { act("reset") }
        } message: {
            Text("The \(String(format: "%.1f", progress * 100))% your Mac has solved is thrown away, and the timer goes back to zero.")
        }
    }

    private func clock(_ seconds: Double) -> some View {
        let s = max(0, Int(seconds)), days = s / 86400
        let time = String(format: "%d:%02d:%02d", s % 86400 / 3600, s % 3600 / 60, s % 60)
        return Text(days > 0 ? "\(days) day\(days == 1 ? "" : "s") \(time)" : time).font(.text(17)).monospacedDigit().foregroundStyle(Ink.dark)
            .accessibilityLabel("Worked on it for \(Words.left(seconds))")
    }
}
