// "Check for Updates": asks GitHub which release is the latest, when you press it and once a day while the app is open
// (you can switch that off where it answers). Nothing about you is sent.
// "Update" then downloads that release, checks it, puts it in this app's place and opens it. Your data isn't in the app,
// and what's blocked on the Mac is up to a service of its own, so locks stay on meanwhile.

import AppKit
import CryptoKit

enum Updates {
    static let releases = "https://github.com/krlberg/askesis/releases"
    static var installed: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    enum Result: Equatable { case checking, latest, newer(String, sha256: String?), failed }

    /// "v1.10" -> [1, 10]. Nil if it isn't a version, so nothing else ever ends up in an address.
    static func numbers(_ version: String) -> [Int]? {
        let parts = (version.hasPrefix("v") ? String(version.dropFirst()) : version).split(separator: ".", omittingEmptySubsequences: false)
        let all = parts.compactMap { p in p.count < 6 && p.allSatisfy { ("0"..."9").contains($0) } ? Int(p) : nil }
        return all.count == parts.count && (1...4).contains(all.count) ? all : nil
    }

    /// Number by number: 1.10 comes after 1.9.
    static func isNewer(_ a: String, than b: String) -> Bool {
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    static func check(installed: String) async -> Result {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String; let digest: String? }
            let tag_name: String
            let assets: [Asset]
        }
        var ask = URLRequest(url: URL(string: "https://api.github.com/repos/krlberg/askesis/releases/latest")!, timeoutInterval: 15)
        ask.setValue("Askesis", forHTTPHeaderField: "User-Agent")
        ask.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, reply) = try? await URLSession(configuration: .ephemeral).data(for: ask), (reply as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data), let n = numbers(release.tag_name) else { return .failed }
        guard isNewer(release.tag_name, than: installed) else { return .latest }
        let v = n.map(String.init).joined(separator: ".")
        let digest = release.assets.first { $0.name == file(v) }?.digest
        return .newer(v, sha256: digest?.hasPrefix("sha256:") == true ? String(digest!.dropFirst(7)) : nil)
    }

    // MARK: getting it

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func file(_ version: String) -> String { "Askesis-\(version)-mac.zip" }

    /// A new folder next to the app (or at least on the same disk), so putting the new version in place is only a rename.
    static func workspace(for app: URL) throws -> URL {
        guard app.pathExtension == "app", !app.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Problem("Askesis can't replace itself where it is now. Move it to Applications first.")
        }
        return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    }

    /// Downloads a release and unpacks it. It's only used if it's exactly the file GitHub lists for that release, its
    /// signature is whole, and it is Askesis in that version.
    static func download(_ version: String, sha256: String, into folder: URL, id: String, progress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        let zip = folder.appendingPathComponent("new.zip"), out = folder.appendingPathComponent("new")
        let from = URL(string: releases + "/download/v\(version)/" + file(version))!
        let (got, reply) = try await URLSession(configuration: .ephemeral).download(from: from, delegate: Watcher(progress))
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("GitHub didn't send the new version. Try again later.") }
        try FileManager.default.moveItem(at: got, to: zip)
        return try await Task.detached {
            let sum = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard sum == sha256.lowercased() else { throw Problem("The download isn't the file GitHub lists, so it wasn't used.") }
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
            try run("/usr/bin/ditto", "-x", "-k", zip.path, out.path)
            let app = out.appendingPathComponent("Askesis.app")
            try run("/usr/bin/codesign", "--verify", "--deep", "--strict", app.path)
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleIdentifier"] as? String == id, info?["CFBundleShortVersionString"] as? String == version else {
                throw Problem("The download isn't Askesis \(version), so it wasn't used.")
            }
            return app
        }.value
    }

    /// Puts the new app where the old one is. If that doesn't work, the old one is back as it was.
    static func replace(_ app: URL, with new: URL, in folder: URL) throws {
        let fm = FileManager.default, old = folder.appendingPathComponent("old.app")
        try fm.moveItem(at: app, to: old)
        do { try fm.moveItem(at: new, to: app) } catch {
            try fm.moveItem(at: old, to: app)
            throw error
        }
    }

    /// Opens the app again as soon as this one has quit, and clears the folder it worked in.
    static func reopen(_ app: URL, clearing folder: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done; /bin/rm -rf \"$3\"; exec /usr/bin/open \"$2\"",
                       "sh", String(ProcessInfo.processInfo.processIdentifier), app.path, folder.path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem("The download is damaged, so it wasn't used. Try again.") }
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate {
        let tell: @Sendable (Progress) -> Void
        init(_ tell: @escaping @Sendable (Progress) -> Void) { self.tell = tell }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { tell(task.progress) }
    }
}

/// Looking once a day. On unless you untick it, under what Check for Updates answers.
enum DailyUpdates {
    static let key = "updatesDaily", last = "updatesChecked"
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// At most once in 24 hours. (A date that hasn't come yet is from a wrong clock.)
    static var due: Bool {
        guard on else { return false }
        guard let then = UserDefaults.standard.object(forKey: last) as? Date else { return true }
        return !(0..<86400).contains(Date().timeIntervalSince(then))
    }
}

extension AppModel {
    /// Nothing is open or going on, so a question isn't in the way.
    private var idle: Bool { unlocked && !anySheetOpen && !busy && lockScene == nil && !showingError && front != nil && front?.sheetParent == nil && (NSApp.isActive || isDemo) }

    /// Once a day, by itself. It only says something if there's a new version.
    func checkDaily(installed: String = Updates.installed) async {
        guard DailyUpdates.due, Date() >= nextUpdateCheck, update == nil, idle else { return }
        nextUpdateCheck = Date().addingTimeInterval(3600)  // if there's no answer
        let answer = await Updates.check(installed: installed)
        switch answer {
        case .newer:
            guard update == nil, idle else { nextUpdateCheck = Date().addingTimeInterval(60); return }  // you've started something meanwhile
            UserDefaults.standard.set(Date(), forKey: DailyUpdates.last)
            update = answer
            await tell(answer, installed: installed)
            update = nil
        case .latest: UserDefaults.standard.set(Date(), forKey: DailyUpdates.last)
        case .failed, .checking: break
        }
    }

    /// Askesis > Check for Updates…
    func checkForUpdates(installed: String = Updates.installed) {
        guard update == nil else { return }
        update = .checking
        Task {
            let answer = await Updates.check(installed: installed)
            update = answer
            await tell(answer, installed: installed)
            update = nil
        }
    }

    /// In front of whatever is open, a sheet too.
    private var front: NSWindow? {
        guard var w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return nil }
        while let s = w.attachedSheet { w = s }
        return w
    }

    private func tell(_ answer: Updates.Result, installed: String) async {
        guard let w = front else { return }
        let a = NSAlert()
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Check once a day"
        a.suppressionButton?.state = DailyUpdates.on ? .on : .off
        defer { DailyUpdates.on = a.suppressionButton?.state == .on }
        switch answer {
        case .newer(let v, let sha256):
            let free = !anySheetOpen && !busy
            a.messageText = "Askesis \(v) Is Out"
            a.informativeText = "You have \(installed). " + (free ? "Askesis closes and opens again. Your locks stay on." : "Finish what you have open, then check again to update.")
            if free { a.addButton(withTitle: "Update") }
            a.addButton(withTitle: free ? "Later" : "OK")
            a.addButton(withTitle: "What's New")
            let pressed = await a.beginSheetModal(for: w)
            DailyUpdates.on = a.suppressionButton?.state == .on  // now: updating quits the app
            if pressed == (free ? .alertThirdButtonReturn : .alertSecondButtonReturn) {
                openRelease(v)
            } else if free, pressed == .alertFirstButtonReturn {
                await getUpdate(v, sha256, in: w)
            }
            return
        case .latest:
            a.messageText = "You're Up to Date"
            a.informativeText = "Askesis \(installed) is the latest version."
        case .failed, .checking:
            a.messageText = "Couldn't Check for Updates"
            a.informativeText = "GitHub didn't answer. Try again later."
        }
        await a.beginSheetModal(for: w)
    }

    private func openRelease(_ version: String) {
        if !isDemo { NSWorkspace.shared.open(URL(string: Updates.releases + "/tag/v" + version)!) }
    }

    /// Downloads it behind a bar with Cancel, then swaps the app and reopens it.
    private func getUpdate(_ version: String, _ sha256: String?, in w: NSWindow) async {
        let app = Bundle.main.bundleURL
        var folder: URL?
        do {
            guard let sha256 else { throw Updates.Problem("GitHub doesn't list a checksum for this version, so it can't be checked.") }
            let f = try Updates.workspace(for: app)
            folder = f
            let a = NSAlert(), bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 230, height: 20))
            bar.isIndeterminate = false
            a.messageText = "Getting Askesis \(version)…"
            a.accessoryView = bar
            a.addButton(withTitle: "Cancel")
            let work = Task {
                defer { w.endSheet(a.window, returnCode: .OK) }
                return try await Updates.download(version, sha256: sha256, into: f, id: Bundle.main.bundleIdentifier ?? "") { p in
                    Task { @MainActor in bar.observedProgress = p }
                }
            }
            if await a.beginSheetModal(for: w) != .OK {
                work.cancel()
                _ = try? await work.value
                try? FileManager.default.removeItem(at: f)
                return
            }
            let new = try await work.value
            guard !isDemo else { return }
            try Updates.replace(app, with: new, in: f)
            try Updates.reopen(app, clearing: f)
            NSApp.terminate(nil)
        } catch {
            // (If the old app couldn't be put back, it's still in that folder.)
            if let folder, FileManager.default.fileExists(atPath: app.path) { try? FileManager.default.removeItem(at: folder) }
            let a = NSAlert()
            a.messageText = "Couldn't Update"
            a.informativeText = error.localizedDescription
            a.addButton(withTitle: "Get It on GitHub")
            a.addButton(withTitle: "Cancel")
            if await a.beginSheetModal(for: w) == .alertFirstButtonReturn { openRelease(version) }
        }
    }
}
