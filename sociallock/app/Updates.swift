// "Check for Updates": asks GitHub which release is the latest, only when you press it. Nothing about you is sent,
// and nothing is installed for you: the button opens that release's page.

import AppKit
import SwiftUI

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
    /// `aloud`: from the menu, where the answer needs a window of its own.
    func checkForUpdates(aloud: Bool = false, installed: String = Updates.installed) {
        guard update != .checking else { return }
        update = .checking
        Task {
            async let answer = Updates.check(installed: installed)
            try? await Task.sleep(for: .seconds(0.4))  // long enough to see that it looked
            update = await answer
            if aloud && !anySheetOpen { showingUpdate = true }
        }
    }

    func openRelease() {
        var page = Updates.releases + "/latest"
        if case .newer(let v) = update { page = Updates.releases + "/tag/v" + v }
        if !isDemo { NSWorkspace.shared.open(URL(string: page)!) }
    }

    var updateText: String {
        switch update {
        case nil: "Version \(Updates.installed)"
        case .checking: "Checking…"
        case .latest: "Version \(Updates.installed) is the latest"
        case .newer(let v): "Version \(v) is out. You have \(Updates.installed)."
        case .failed: "Couldn't reach GitHub. Try again later."
        }
    }

    var updateIsOut: Bool { if case .newer = update { true } else { false } }
}

/// The last line of the first page: which version this is, and a button to look for a newer one.
struct VersionLine: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        LabeledContent {
            if model.updateIsOut {
                Button("Get It on GitHub") { model.openRelease() }.controlSize(.small)
            } else {
                Button("Check for Updates") { model.checkForUpdates() }.controlSize(.small).disabled(model.update == .checking)
            }
        } label: {
            HStack(spacing: 13) {
                MarkView(mark: .bookmark, size: 27, colour: 0xE0A63A)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Askesis").font(.text(16.5)).foregroundStyle(Ink.dark)
                    HStack(spacing: 6) {
                        if model.update == .latest { MarkView(mark: .ok, size: 14) }
                        if model.update == .failed { MarkView(mark: .warning, size: 14) }
                        Text(model.updateText).font(.text(13)).foregroundStyle(Ink.soft)
                    }
                }
            }
        }
    }
}

/// The answer to Askesis > Check for Updates….
struct UpdateAlert: ViewModifier {
    @EnvironmentObject var model: AppModel
    func body(content: Content) -> some View {
        content.alert(model.updateIsOut ? "An Update Is Out" : model.update == .failed ? "Couldn't Check" : "You're Up to Date", isPresented: $model.showingUpdate) {
            if model.updateIsOut {
                Button("Get It on GitHub") { model.openRelease() }
                Button("Later", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: {
            Text(model.updateText)
        }
    }
}
