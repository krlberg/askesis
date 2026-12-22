// Askesis: a few plain notifications along the way (one week, halfway, a week left, tomorrow, the date).
// They're scheduled with macOS, so they arrive even when the app isn't running.

import Foundation
import UserNotifications

enum Milestones {
    private static var lastSignature = ""
    private static var asked = false

    static var available: Bool {
        Bundle.main.bundleIdentifier != nil && env["SOCIALLOCK_NO_NOTIFY"] == nil
    }

    struct Note { let id: String; let at: Date; let title: String; let body: String }

    static func plan(main: VaultInfo, backup: VaultInfo?, owns: [(String, Date)] = []) -> [Note] {
        var out: [Note] = []
        for (label, date) in owns {
            out.append(Note(id: "own.\(label).open", at: date, title: "\(label) is open",
                            body: "Its date is here. Copy its password from Askesis."))
            if date.timeIntervalSinceNow > 2 * 86400 {
                out.append(Note(id: "own.\(label).tomorrow", at: date.addingTimeInterval(-86400), title: "\(label) opens tomorrow",
                                body: "At \(Words.time(date))."))
            }
        }
        return out.filter { $0.at > Date().addingTimeInterval(30) }
    }

    static func schedule(main: VaultInfo, backup: VaultInfo?, owns: [(String, Date)] = []) {
        guard available, main.exists else { return }
        let notes = plan(main: main, backup: backup, owns: owns)
        let sig = notes.map { "\($0.id)@\(Int($0.at.timeIntervalSince1970))" }.joined(separator: ",")
        guard sig != lastSignature else { return }
        lastSignature = sig
        let center = UNUserNotificationCenter.current()
        let go = {
            center.removeAllPendingNotificationRequests()  // only Askesis's own reminders
            for n in notes {
                let c = UNMutableNotificationContent()
                c.title = n.title
                c.body = n.body
                c.sound = .default
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: n.at.timeIntervalSinceNow, repeats: false)
                center.add(UNNotificationRequest(identifier: n.id, content: c, trigger: trigger))
            }
        }
        if asked { go(); return }
        asked = true
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in DispatchQueue.main.async(execute: go) }
    }
}
