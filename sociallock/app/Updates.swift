// "Check for Updates": asks GitHub which release is the latest, only when you press it. Nothing about you is sent,
// and nothing is installed for you: the button opens that release's page.

import AppKit

enum Updates {
    static let releases = "https://github.com/krlberg/askesis/releases"
    static var installed: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    enum Result: Equatable { case checking, latest, newer(String), failed }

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
        struct Release: Decodable { let tag_name: String }
        var ask = URLRequest(url: URL(string: "https://api.github.com/repos/krlberg/askesis/releases/latest")!, timeoutInterval: 15)
        ask.setValue("Askesis", forHTTPHeaderField: "User-Agent")
        ask.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, reply) = try? await URLSession(configuration: .ephemeral).data(for: ask), (reply as? HTTPURLResponse)?.statusCode == 200,
              let tag = (try? JSONDecoder().decode(Release.self, from: data))?.tag_name, let n = numbers(tag) else { return .failed }
        return isNewer(tag, than: installed) ? .newer(n.map(String.init).joined(separator: ".")) : .latest
    }
}

extension AppModel {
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
    private func tell(_ answer: Updates.Result, installed: String) async {
        guard var w = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
        while let s = w.attachedSheet { w = s }
        let a = NSAlert()
        var page: String?
        switch answer {
        case .newer(let v):
            a.messageText = "Askesis \(v) Is Out"
            a.informativeText = "You have \(installed)."
            page = Updates.releases + "/tag/v" + v
            a.addButton(withTitle: "Get It on GitHub")
            a.addButton(withTitle: "Later")
        case .latest:
            a.messageText = "You're Up to Date"
            a.informativeText = "Askesis \(installed) is the latest version."
        case .failed, .checking:
            a.messageText = "Couldn't Check for Updates"
            a.informativeText = "GitHub didn't answer. Try again later."
        }
        let pressed = await a.beginSheetModal(for: w)
        if let page, pressed == .alertFirstButtonReturn, !isDemo { NSWorkspace.shared.open(URL(string: page)!) }
    }
}
