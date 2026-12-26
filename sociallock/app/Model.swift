// Askesis: app state. Everything real happens in the engine; this keeps what the window shows.

import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let bridge = Bridge()
    @Published var status: AppStatus?
    @Published var fatal: String?
    @Published var errorText = ""
    @Published var errorTitle = "Askesis Couldn't Finish"
    @Published var showingError = false
    @Published var clipUntil: Date?
    @Published var now = Date()
    @Published var busy = false
    @Published var lockFlow: LockFlow?
    @Published var relockVault: String?
    @Published var sealTextFor: SealTarget?
    @Published var addingMailbox = false
    @Published var addingAccount = false
    @Published var editingAccount: String?
    @Published var askStartOver = false
    /// Touch ID (or the Mac's password) opens the app, like the Passwords app.
    @Published var unlocked = false
    @Published var protecting: ProtectTarget?
    @Published var recovering = false { didSet { if oldValue && !recovering { listen() } } }
    @Published var merging = false
    /// Goes up every time Askesis locks, so an unlock that was still running can't open it afterwards.
    private var lockCount = 0
    private var vaultKey: Data?      // only while unlocked
    private var headers: [[String: Any]] = []
    /// Before the window opens: getting ready, then waiting for your finger.
    enum Asking { case no, starting, slow, touch }
    @Published var asking = Asking.no
    @Published private(set) var touchView: LAAuthenticationView?  // waits for a finger, on the lock screen itself
    @Published private(set) var canTouch = AppModel.touchWorks()
    private var prompt: LAContext?
    private var promptIsDialog = false  // macOS's own window, over everything
    private var askPassword = false     // that window is next, once what's asking now is put away
    private var away = false            // the screen is locked or off
    private var lockTimer: Timer?
    @Published var authFailed = false
    @Published var resealing: String?
    @Published var showingCopies = false
    @Published var sealingSaved: String?
    @Published var removing: String?  // asked about first: something is kept for it
    static let tabs = ["passwords", "mac", "iphone", "ipad"]
    @Published var tab = "passwords"
    @Published var draftingMode = false  // hidden ⇧⌘E easter egg: blueprint grid + reversed ship

    func selectTab(_ key: String) {
        guard unlocked, main.exists, Self.tabs.contains(key), key != tab else { return }
        tab = key
    }

    func stepTab(_ delta: Int) {
        guard unlocked, main.exists else { return }
        let i = Self.tabs.firstIndex(of: tab) ?? 0
        tab = Self.tabs[(i + delta + Self.tabs.count) % Self.tabs.count]
    }

    /// 0...1: how far along the sealed password that opens next is. 1 if they're all open, nil if there are none.
    var lockProgress: Double? {
        var vaults = ownVaults.filter { (main.accounts[$0.account]?.passwords ?? 0) > 0 }.map { vault($0.name) }
        if main.exists, main.accounts.values.contains(where: { $0.vault == nil && $0.passwords > 0 }) { vaults.append(main) }
        let at = now.timeIntervalSince1970
        if !vaults.isEmpty, vaults.allSatisfy({ $0.isOpen(at: now) }) { return 1 }
        return vaults.filter { !$0.isOpen(at: now) }.compactMap { v -> (left: Double, done: Double)? in
            if v.method == "puzzle" { let p = v.puzzleProgress ?? 0; return ((v.puzzleDays ?? 0) * 86400 * (1 - p), p) }
            guard let start = v.createdTs, v.unlockTs > start else { return nil }
            return (v.unlockTs - at, (at - start) / (v.unlockTs - start))
        }.min { $0.left < $1.left }.map { max(0, min(1, $0.done)) }
    }
    @Published var savingNote: String?
    @Published var passwordPlaces: [PasswordPlace] = []
    @Published var phones: [Handheld: PhoneStatus] = [:]
    @Published var phoneMaking: Handheld?
    @Published var mac: MacStatus?
    @Published var macTrusted = false  // whether this Mac accepts the YouTube filter's certificate
    @Published var macEditing: MacProfile?
    @Published var macLocking: MacProfile?
    @Published var phoneInstalling: Handheld?
    @Published var phonePasswordText: String?
    @Published var opened: [String: [OpenedAccount]] = [:]
    @Published var lockScene: LockScene? {  // the big lock in front of everything (BigLock.swift)
        didSet { if lockScene == nil, oldValue?.kind == .unlocked, unlocked { Epictetus.celebrate() } }  // stars, once you can see him again
    }
    @Published var update: Updates.Result?
    var nextUpdateCheck = Date.distantPast  // no sooner than this, see checkDaily
    let waitlist = Waitlist()

    private var ticker: Timer?
    private var poller: Timer?
    private var started = false

    var main: VaultInfo { status?.main ?? VaultInfo() }
    var backup: VaultInfo { status?.backup ?? VaultInfo() }
    func vault(_ name: String) -> VaultInfo {
        name == "social" ? main : name == "backup" ? backup : (status?.others[name] ?? VaultInfo())
    }

    /// Where an account's passwords are sealed: Tuta in the backup vault, an account with its own date in its own vault.
    func vaultName(for account: String) -> String {
        if account == "tuta", backup.exists, backup.accounts["tuta"] != nil { return "backup" }
        if let own = main.accounts[account]?.vault, vault(own).exists { return own }
        return "social"
    }

    /// Accounts with their own date, by vault name.
    var ownVaults: [(name: String, account: String)] {
        main.accounts.compactMap { k, v in
            guard let own = v.vault, vault(own).exists else { return nil }
            return (own, k)
        }.sorted { $0.account < $1.account }
    }

    // MARK: start / stop

    private static func hasTools() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    func start() {
        guard !started else { return }
        started = true
        guard FileManager.default.isExecutableFile(atPath: launcherPath) else {
            fatal = "Askesis's files are missing. Reinstall with: social-lock install"
            return
        }
        guard Self.hasTools() else {  // the engine is Python, which comes with them
            fatal = "It needs Apple's Command Line Tools. In Terminal, run: xcode-select --install\nThen open Askesis again."
            return
        }
        do { try bridge.start() } catch {
            fatal = "Couldn't start Askesis's engine: \(error.localizedDescription)"
            return
        }
        bridge.onStop = { [weak self] in self?.show("Askesis's engine stopped. Quit and open the app again.", bad: true) }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        ticker?.tolerance = 0.3
        poller = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                // Nobody's looking: it catches up when you come back to it.
                guard let self, self.lockFlow == nil, NSApp.isActive || self.solvingSomething else { return }
                await self.refresh(quiet: true)
                if self.unlocked { await self.checkWaiting() }
                if !isDemo { await self.checkDaily() }
            }
        }
        poller?.tolerance = 10
        let workspace = NSWorkspace.shared.notificationCenter, system = DistributedNotificationCenter.default()
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.away = true; self?.lock() }
            }
        }
        system.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.away = true; self?.lock() }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if !Self.screenLocked() { self?.cameBack() } }  // else it's the Mac's own lock screen that needs the finger
            }
        }
        system.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cameBack() }
        }
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in self?.otherAppCame(app) }
        }
        authenticate()  // first in line, so nothing else holds up Touch ID
        Task { await refresh() }
    }

    // MARK: unlocking

    /// Whether Touch ID can be used right now. Not with the lid closed, without a sensor, or after too many wrong fingers.
    private static func touchWorks() -> Bool {
        !isDemo && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    private static func screenLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Someone is in front of Askesis, not of another app or the Mac's own lock screen.
    private var inFront: Bool { isDemo || (NSApp.isActive && !away) }

    /// Waits for a finger while Askesis is in front, inside its own window. It never opens macOS's password window: that
    /// one covers every other app, so it only comes when you ask for it (`passwordPressed`).
    private func listen() {
        guard started, !unlocked, !authFailed, !recovering, inFront else { return }
        authenticate()
    }

    /// Touch ID in the window, or with `dialog` macOS's own window, which also takes the Mac's password. With protection
    /// set up, that's what makes the Secure Enclave release the vault key, so there's no way around it; before that, it
    /// only opens the window.
    private func authenticate(dialog: Bool = false) {
        guard !unlocked, asking == .no, bridge.isRunning else { return }
        canTouch = Self.touchWorks()
        guard dialog || canTouch || isDemo else { return }
        let inWindow = canTouch && !dialog
        asking = .starting
        let count = lockCount
        Task {
            try? await Task.sleep(for: .seconds(2))
            if asking == .starting { asking = .slow }
        }
        Task {
            defer {
                asking = .no
                prompt = nil
                touchView = nil
                if askPassword { askPassword = false; authenticate(dialog: true) } else { listen() }
            }
            do {
                let r = try await keyFiles()
                guard count == lockCount, inFront, !askPassword else { return }  // you went elsewhere in the meantime
                headers = r.headers
                if r.state != "none", r.device == nil { authFailed = true; recovering = true; return }  // a new Mac
                let ctx = LAContext()
                ctx.localizedReason = "open your passwords"
                if inWindow { touchView = LAAuthenticationView(context: ctx, controlSize: .regular) }  // from here on, ctx asks in there
                prompt = ctx
                promptIsDialog = !inWindow
                asking = .touch
                if let device = r.device, r.state != "none" {
                    if inWindow {
                        guard try await ctx.evaluateAccessControl(DeviceKey.access(), operation: .useKeyKeyExchange, localizedReason: "open your passwords") else { throw CryptError(message: "") }
                    }
                    let key = try await Task.detached { try DeviceKey.open(device, context: ctx) }.value
                    guard count == lockCount, !unlocked else { return }
                    try await callStatus("unlock", ["key": key.base64EncodedString()])
                    guard count == lockCount else { return }  // lock() has already told the engine to forget it
                    vaultKey = key
                } else if !isDemo {
                    let policy: LAPolicy = inWindow ? .deviceOwnerAuthenticationWithBiometrics : .deviceOwnerAuthentication
                    guard try await ctx.evaluatePolicy(policy, localizedReason: "open your passwords") else { throw CryptError(message: "") }
                }
                guard count == lockCount, !unlocked else { return }
                opensNow()
                if let all = try? await keyFiles(all: true).headers { headers = all }
            } catch let e as BridgeError {
                authFailed = true
                show(e.message, bad: true, title: "Askesis Couldn't Unlock")
            } catch {
                let e = error as NSError
                let code = e.domain == LAError.errorDomain ? LAError.Code(rawValue: e.code) : nil
                // Put away by Askesis, or you pressed Cancel in macOS's window: that's no failure.
                if code == .appCancel || (!inWindow && code == .userCancel) { return }
                canTouch = Self.touchWorks()
                authFailed = true  // no match: the lock screen offers to try again
            }
        }
    }

    /// Takes away whatever is asking, in the window or over it.
    private func putAwayPrompt() {
        askPassword = false
        prompt?.invalidate()
    }

    /// The Unlock button.
    func unlockPressed() {
        guard canTouch || isDemo else { return passwordPressed() }
        away = false
        authFailed = false
        authenticate()
    }

    /// macOS's own window, which takes the Mac's password. If it's already up but got lost behind something, it comes again.
    func passwordPressed() {
        away = false
        authFailed = false
        if asking == .no { authenticate(dialog: true) } else { askPassword = true; prompt?.invalidate() }
    }

    /// Another app came to the front. macOS's window would stay over it, so it goes. (It counts as an app too, but
    /// not a regular one, so its own arrival doesn't put it away.)
    private func otherAppCame(_ app: NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, app != .current, prompt == nil || promptIsDialog else { return }
        putAwayPrompt()
    }

    /// The Mac is awake and unlocked again.
    private func cameBack() {
        away = false
        listen()
    }

    private func opensNow() {
        withAnimation(.smooth(duration: 0.3)) { unlocked = true }
        putAwayPrompt()  // the recovery key got here first
        authFailed = false
        recovering = false
        openTried = []
        Epictetus.smile()
        if !isDemo { Task { try? await Task.sleep(for: .seconds(3)); await checkDaily() } }
        if let s = status {
            autoOpen(s)
            Task { await checkPasswords() }
            Task { await checkWaiting(); celebrate() }
            if s.protection.state == "none" && s.main.exists { protecting = ProtectTarget(renewing: false) }
        }
    }

    /// The public key files and this Mac's wrapped key.
    /// Without `all`, only what this Mac needs for Touch ID: no other folder is looked at, so it's immediate.
    private func keyFiles(all: Bool = false) async throws -> (state: String, headers: [[String: Any]], device: [String: Any]?) {
        let o = try JSONSerialization.jsonObject(with: try await bridge.call("key-files", all ? ["all": true] : [:])) as? [String: Any] ?? [:]
        return (o["state"] as? String ?? "none", o["headers"] as? [[String: Any]] ?? [], o["device"] as? [String: Any])
    }

    /// Saving and sealing both need the key, so the paper comes first.
    func needProtection() throws {
        if status?.protection.state == "none" {
            throw CryptError(message: "Set up your recovery key first, with pen and paper: Backups, Details, Protect Saved Passwords.")
        }
    }

    func draftProtection(renewing: Bool) throws -> ProtectionDraft {
        let rec = try VaultCrypto.newRecoveryKey()
        if renewing {
            guard let vaultKey, let h = headers.filter({ VaultCrypto.checkHeader($0, key: vaultKey) })
                .max(by: { ($0["rev"] as? Int ?? 0) < ($1["rev"] as? Int ?? 0) }), let id = h["vault_id"] as? String else {
                throw CryptError(message: "Lock Askesis, unlock it, and try again.")
            }
            return ProtectionDraft(key: vaultKey, recovery: rec,
                                   header: try VaultCrypto.makeHeader(key: vaultKey, vaultId: id, rev: (h["rev"] as? Int ?? 0) + 1, recovery: rec), renewing: true)
        }
        let key = try VaultCrypto.random(32)
        return ProtectionDraft(key: key, recovery: rec,
                               header: try VaultCrypto.makeHeader(key: key, vaultId: UUID().uuidString, rev: 1, recovery: rec), renewing: false)
    }

    /// The recovery key was typed back correctly. This Mac's own key is made and tried first; then the engine saves
    /// the key files, encrypts, checks every copy, and only then removes the readable files.
    func commitProtection(_ d: ProtectionDraft) async throws {
        let key = d.key.base64EncodedString(), count = lockCount
        if d.renewing {
            try await callStatus("new-recovery", ["header": d.header])
        } else {
            try await enrollThisMac(d.key, vaultId: d.header["vault_id"] as? String ?? "")
            guard count == lockCount else { throw CryptError(message: "Askesis locked before this finished, so nothing was changed. Start again with a new recovery key.") }
            try await callStatus("protect", ["key": key, "header": d.header])
            guard count == lockCount else { return }
            vaultKey = d.key
        }
        headers = try await keyFiles(all: true).headers
    }

    private func enrollThisMac(_ key: Data, vaultId: String) async throws {
        let device = try DeviceKey.make(for: key, vaultId: vaultId)
        let ctx = LAContext()
        ctx.localizedReason = "use Touch ID for your passwords"
        guard try await Task.detached(operation: { try DeviceKey.open(device, context: ctx) }).value == key else {
            throw CryptError(message: "This Mac's Secure Enclave didn't return the key.")
        }
        _ = try await bridge.call("device-key", ["device": device])
    }

    func unlockWithRecovery(_ typed: String) {
        run {
            let r = try await self.keyFiles(all: true)
            var found: (Data, [String: Any])?
            var problem: Error = CryptError(message: "The key file is missing. Put your Askesis folder back in Documents or iCloud Drive first.")
            for h in r.headers where found == nil {
                do { found = (try VaultCrypto.recover(h, recovery: typed), h) } catch { problem = error }
            }
            guard let (key, h) = found else { throw problem }
            let count = self.lockCount
            try await self.callStatus("unlock", ["key": key.base64EncodedString()])
            guard count == self.lockCount else { return }
            self.vaultKey = key
            self.headers = r.headers
            self.opensNow()
            // From now on Touch ID does it. If that fails, the recovery key still works next time.
            try await self.enrollThisMac(key, vaultId: h["vault_id"] as? String ?? "")
        }
    }

    func mergeWithRecovery(_ typed: String) {
        run {
            let r = try await self.keyFiles(all: true)
            guard let key = r.headers.lazy.compactMap({ try? VaultCrypto.recover($0, recovery: typed) }).first(where: { $0 != self.vaultKey }) else {
                throw CryptError(message: "That recovery key doesn't open the other passwords.")
            }
            try await self.callStatus("merge", ["key": key.base64EncodedString()])
            self.merging = false
        }
    }

    /// Forgets the key here and in the engine. Runs after 5 minutes in the background, and when the screen locks
    /// or the Mac sleeps.
    func lock() {
        lockCount += 1
        lockTimer?.invalidate()
        putAwayPrompt()
        authFailed = false
        unlocked = false
        vaultKey = nil
        opened = [:]
        openTried = []
        if !busy { protecting = nil }  // while it's saving, let it finish and say how it went
        merging = false
        lockScene = nil
        Task { try? await callStatus("lock") }
        listen()  // still in front: a finger opens it again
    }

    func appResigned() {
        if !promptIsDialog { putAwayPrompt() }  // a finger is meant for the app in front (macOS's window takes the front itself)
        lockTimer?.invalidate()
        lockTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in Task { @MainActor in self?.lock() } }
    }
    func appActivated() {
        lockTimer?.invalidate()
        if unlocked && lockFlow == nil { Task { await refresh(quiet: true) } }
        if away, !Self.screenLocked() { away = false }
        listen()
    }

    private var stopping = false

    func stop() {
        stopping = true  // the engine ends with the app: that's no problem to report
        ticker?.invalidate()
        poller?.invalidate()
        bridge.stop()
    }

    private func tick() {
        let n = Date()
        if let c = clipUntil, c <= n { clipUntil = nil }
        if waitlist.anyOpened { celebrate() }
        // Redraw every second only when something on screen ticks in seconds; otherwise once a minute. (The clipboard
        // countdown ticks by itself.)
        let fast = [main, backup].contains { $0.exists && abs($0.unlockTs - n.timeIntervalSince1970) < 3600 }
        if fast || Calendar.current.component(.second, from: n) == 0 || n.timeIntervalSince(now) > 60 { now = n }
    }

    // MARK: talking to the engine

    func call<T: Decodable>(_ path: String, _ body: [String: Any] = [:], as: T.Type) async throws -> T {
        let data = try await bridge.call(path, body)
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            throw BridgeError(message: "The engine sent something unexpected (\(path)).")
        }
    }

    @discardableResult
    func callStatus(_ path: String, _ body: [String: Any] = [:]) async throws -> AppStatus {
        let s = try await call(path, body, as: AppStatus.self)
        apply(s)
        return s
    }

    private var solvingSomething: Bool { main.solving || backup.solving || main.accounts.values.contains { $0.solving } }

    func apply(_ s: AppStatus) {
        watchVaults(s)
        guard s != status else { autoOpen(s); return }  // the same as before: nothing to draw again
        status = s
        if s.clipUntil > Date().timeIntervalSince1970 { clipUntil = Date(timeIntervalSince1970: s.clipUntil) }
        now = Date()
        let owns: [(String, Date)] = s.main.accounts.compactMap { k, v in
            guard v.vault != nil, let d = v.unlockDate else { return nil }
            return (s.main.platform(k).label, d)
        }
        Milestones.schedule(main: s.main, backup: s.backup, owns: owns)
        autoOpen(s)
    }

    private var openTried: Set<String> = []

    /// When a date comes (or a puzzle is solved), open that vault by itself. Passwords are never shown, only copied.
    private func autoOpen(_ s: AppStatus) {
        guard unlocked else { return }
        var names: [String] = []
        if s.main.isOpen(at: Date()) && s.main.accounts.values.contains(where: { $0.passwords > 0 }) { names.append("social") }
        for (name, v) in s.others where v.exists && v.isOpen(at: Date()) && v.accounts.values.contains(where: { $0.passwords + $0.other > 0 }) {
            names.append(name)
        }
        for name in names where opened[name] == nil && !openTried.contains(name) {
            openTried.insert(name)
            Task {
                if let r = try? await self.call("open", ["vault": name], as: OpenedVault.self) {
                    withAnimation(.smooth(duration: 0.3)) { self.opened[name] = r.accounts }
                    self.waitlist.opened("vault:" + name)
                    self.celebrate()
                }
            }
        }
    }

    /// The sealed accounts that are still locked, soonest first: (name, opens).
    var sealedAccounts: [(String, Date)] {
        main.accounts.compactMap { k, v -> (String, Date)? in
            guard v.state == .locked, v.method != "puzzle", v.vault != nil, let d = v.unlockDate, d > now else { return nil }
            return (main.platform(k).label, d)
        }.sorted { $0.1 < $1.1 }
    }

    /// The opened secrets for one account in one vault, newest first (empty until it has opened).
    func secrets(_ vault: String, _ account: String) -> [OpenedSecret] {
        opened[vault]?.first { $0.account == account }?.secrets ?? []
    }

    /// Copies an opened password without ever showing it (index 0 is the newest).
    func copyOpened(_ vault: String, _ account: String, index: Int = 0) {
        run {
            if self.opened[vault] == nil {
                let r = try await self.call("open", ["vault": vault], as: OpenedVault.self)
                self.opened[vault] = r.accounts
            }
            let list = self.secrets(vault, account).filter { $0.kind == "password" }
            guard index < list.count else { throw BridgeError(message: "Nothing sealed for it there.") }
            let r = try await self.call("copy", ["what": "secret", "id": list[index].id], as: ClipReply.self)
            self.clipUntil = Date(timeIntervalSince1970: r.clip_until)
            Epictetus.smile()
            self.show(index == 0 ? "Copied. The clipboard clears itself." : "Older password copied. The clipboard clears itself.")
        }
    }

    func refresh(quiet: Bool = false) async {
        do { try await callStatus("status") } catch {
            if !quiet { show(error.localizedDescription, bad: true) }
        }
    }

    /// Runs one action with the busy state and plain error reporting.
    func run(_ work: @escaping () async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do { try await work() } catch { show(error.localizedDescription, bad: true) }
        }
    }

    /// Problems show as a standard alert. Successes speak through the controls themselves (a Copy button turns
    /// into "Copy Again", a row changes state), so nothing floats over the window.
    func show(_ text: String, bad: Bool = false, title: String = "Askesis Couldn't Finish") {
        guard bad, !stopping else { return }
        errorTitle = title
        errorText = text
        showingError = true
    }

    /// True while any sheet is up, so an alert attaches to the sheet and not (also) to the window behind it.
    var anySheetOpen: Bool {
        lockFlow != nil || addingMailbox || addingAccount || showingCopies || sealTextFor != nil
            || editingAccount != nil || resealing != nil || sealingSaved != nil || removing != nil || relockVault != nil
            || protecting != nil || recovering || merging || phoneMaking != nil || phoneInstalling != nil || macEditing != nil || macLocking != nil || savingNote != nil
    }

    // MARK: actions

    func createVault(_ name: String, until: Date) {
        run {
            let s = try await self.callStatus("init", ["vault": name, "until": untilString(until)])
            self.show(name == "backup" ? "Backup vault made. Saved on this Mac + \(s.verified ?? 0) copies."
                                       : "Ready. Pick an account to start.")
        }
    }

    func relock(_ name: String, until: Date) {
        run {
            try await self.callStatus("relock", ["vault": name, "until": untilString(until)])
            self.opened[name] = nil
            self.relockVault = nil
            self.show(name == "backup" ? "New backup vault made. Now lock Tuta again."
                      : name.hasPrefix("own-") ? "New vault made. Now lock the account again with a new password."
                      : "New vault made. Now lock each account again.")
        }
    }

    func openVault(_ name: String) {
        run {
            let r = try await self.call("open", ["vault": name], as: OpenedVault.self)
            withAnimation(.smooth(duration: 0.3)) { self.opened[name] = r.accounts }
            Epictetus.celebrate()
        }
    }

    func hideOpened(_ name: String) {
        withAnimation(.smooth(duration: 0.25)) { opened[name] = nil }
    }

    func copySecret(_ id: String) {
        run {
            let r = try await self.call("copy", ["what": "secret", "id": id], as: ClipReply.self)
            self.clipUntil = Date(timeIntervalSince1970: r.clip_until)
            Epictetus.smile()
            self.show("Copied. The clipboard clears itself.")
        }
    }

    func clearClipboard() {
        run {
            _ = try await self.bridge.call("clear")
            self.clipUntil = nil
        }
    }

    func sync() {
        run {
            let s = try await self.callStatus("sync")
            await self.checkPasswords()
            self.show("Copies checked: \(s.verified ?? 0) up to date.")
        }
    }

    func forgetPrevious() {
        run {
            try await self.callStatus("forget-previous")
            self.show("The old vault is deleted.")
        }
    }

    func sealClipboard(vault: String, account: String, label: String) {
        run {
            try self.needProtection()
            let r = try await self.call("paste", ["vault": vault, "account": account, "label": label], as: PasteReply.self)
            self.sealTextFor = nil
            self.show("Sealed \(r.chars) characters and cleared the clipboard.")
            await self.refresh()
        }
    }

    func setMeta(_ account: String, vault: String = "social", _ fields: [String: Any], done: String? = nil) {
        run {
            var body = fields
            body["vault"] = vault
            body["account"] = account
            try await self.callStatus("account", body)
            if let done { self.show(done) }
        }
    }

    func addMailbox(provider: String, address: String, users: [String]) {
        let v = main
        var key = provider
        var n = 2
        while v.accounts[key] != nil || key == "tuta" { key = "\(provider)\(n)"; n += 1 }
        run {
            try await self.callStatus("account", ["vault": "social", "account": key, "role": "mailbox",
                                                  "provider": provider, "login": address])
            for u in users { try await self.callStatus("account", ["vault": "social", "account": u, "mailbox": key]) }
            self.addingMailbox = false
            self.show("Added \(address.isEmpty ? Platform.of(provider).label : address).")
        }
    }

    /// Adds a website under the name you gave it. Two accounts on one site are fine, as long as their names differ.
    func addAccount(name: String, site: String, login: String, icon: String = "") {
        guard !nameTaken(name) else { show("\(name) is already on the list. Give this one another name.", bad: true); return }
        let host = Platform.host(site)
        if let key = takenOff(name, host) { return putBack(key, login: login, icon: icon) }
        let base = Platform.keyFor(name) ?? Platform.keyFor(host) ?? "website"
        var key = base, n = 2
        while main.accounts[key] != nil || backup.accounts[key] != nil || Platform.all[key] != nil { key = "\(base)\(n)"; n += 1 }
        run {
            var body: [String: Any] = ["vault": "social", "account": key, "role": "social", "label": name, "site": host, "login": login]
            if !icon.isEmpty { body["icon"] = icon }
            if let m = self.main.mailboxKeys.first { body["mailbox"] = m }
            try await self.callStatus("account", body)
            self.addingAccount = false
            Epictetus.smile()
        }
    }

    func editAccount(_ key: String, name: String, site: String, login: String, icon: String = "") {
        guard !nameTaken(name, except: key) else { show("\(name) is already on the list. Give this one another name.", bad: true); return }
        run {
            var body: [String: Any] = ["vault": "social", "account": key, "label": name == Platform.all[key]?.label ? "" : name, "login": login, "icon": icon]
            let host = Platform.host(site)
            body["site"] = host == Platform.all[key]?.site ? "" : host
            try await self.callStatus("account", body)
            self.editingAccount = nil
        }
    }

    private func nameTaken(_ name: String, except key: String? = nil) -> Bool {
        main.socialKeys.contains { $0 != key && main.platform($0).label.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Something is saved or sealed for it.
    func keeps(_ account: String) -> Bool {
        guard let a = main.accounts[account] else { return false }
        return a.passwords + a.other > 0 || a.plain != nil || a.note || a.vault != nil
    }

    /// Takes it off the list. What's kept for it stays kept, and a lock stays on: then it's only out of sight.
    func removeAccount(_ account: String) {
        let name = main.platform(account).label
        run {
            if Platform.socialOrder.contains(account) {  // these are on the list by themselves
                try await self.callStatus("account", ["vault": "social", "account": account, "hidden": "1"])
            } else {
                try await self.callStatus("remove-account", ["vault": "social", "account": account, "hide": true])
            }
            self.show("\(name) is off the list.")
        }
    }

    /// One that was taken off the list, by its name or else its address.
    private func takenOff(_ name: String, _ host: String) -> String? {
        let off = main.accounts.filter { $0.value.hidden }.keys.sorted()
        return off.first { main.platform($0).label.caseInsensitiveCompare(name) == .orderedSame } ?? off.first { !host.isEmpty && main.platform($0).site == host }
    }

    private func putBack(_ key: String, login: String, icon: String) {
        let kept = keeps(key), name = main.platform(key).label
        run {
            var body: [String: Any] = ["vault": "social", "account": key, "hidden": ""]
            if !login.isEmpty { body["login"] = login }
            if !icon.isEmpty { body["icon"] = icon }
            try await self.callStatus("account", body)
            self.addingAccount = false
            self.show(kept ? "\(name) is back, with everything that was kept for it." : "\(name) is back on the list.")
        }
    }

    /// Opens the lock sheet: make a password, paste it, done.
    func startLock(_ account: String, relockWith: SealChoice? = nil) {
        let v = vaultName(for: account)
        let info = (v == "backup" ? backup : main).accounts[account]
        let flow = LockFlow(model: self, vault: v, account: account)
        flow.login = info?.login ?? ""
        if let d = info?.unlockDate, info?.vault != nil { flow.choice.date = d }
        flow.relockWith = relockWith
        lockFlow = flow
    }

    /// A mailbox you had stayed signed in to for the codes.
    func signedOut(_ account: String) {
        run { try await self.callStatus("account", ["vault": self.vaultName(for: account) == "backup" ? "backup" : "social", "account": account, "stage": ""]) }
    }

    /// Archives every vault (nothing is deleted; they still open on their dates) and starts an empty list.
    func startOver() {
        guard main.exists else { show("There's nothing to archive yet."); return }
        run {
            let s = try await self.callStatus("start-over", ["confirm": "archive"])
            self.opened = [:]
            self.show("Archived. Everything you had still opens on its date. Starting fresh.")
            _ = s
        }
    }

    /// Puzzle seals: "start" (or resume) unlocking, "pause", "stop" or "reset" it. Nothing runs until asked.
    func solve(_ vault: String, _ what: String) {
        run { try await self.callStatus("solve", ["vault": vault, "do": what]) }
    }

    /// Lock again with the same password (nothing changes on the site).
    func reseal(_ account: String, _ choice: SealChoice) {
        resealing = nil
        locking(main.platform(account).label, choice.lockedText) {
            try self.needProtection()
            var body = choice.body
            body["account"] = account
            try await self.callStatus("reseal", body)
            for k in self.opened.keys where k.hasPrefix("own-\(account)") { self.opened[k] = nil }
        }
    }

    /// Opens every saved password in every place, iCloud Drive included, and remembers what it found.
    func checkPasswords() async {
        guard status?.protection.state == "unlocked", let r = try? await call("check-passwords", as: PasswordCheck.self) else { return }
        passwordPlaces = r.places
    }

    func saveNote(_ account: String) {
        run {
            try self.needProtection()
            try await self.callStatus("save-note", ["account": account])
            self.savingNote = nil
            Epictetus.smile()
        }
    }

    func copyNote(_ account: String) { copyItem(["what": "note", "account": account]) }

    private func copyItem(_ body: [String: Any]) {
        run {
            let r = try await self.call("copy", body, as: ClipReply.self)
            self.clipUntil = Date(timeIntervalSince1970: r.clip_until)
            Epictetus.smile()
        }
    }

    func copySaved(_ account: String, index: Int = 0) {
        run {
            let r = try await self.call("copy", ["vault": self.vaultName(for: account) == "backup" ? "backup" : "social", "what": "saved",
                                                 "account": account, "index": index], as: ClipReply.self)
            self.clipUntil = Date(timeIntervalSince1970: r.clip_until)
            Epictetus.smile()
            self.show("Copied. The clipboard clears itself.")
        }
    }

    func sealSaved(_ account: String, _ choice: SealChoice) {
        sealingSaved = nil
        locking(main.platform(account).label, choice.lockedText) {
            try self.needProtection()
            var body = choice.body
            body["account"] = account
            try await self.callStatus("seal-saved", body)
        }
    }

}

struct ProtectTarget: Identifiable { let renewing: Bool; var id: Bool { renewing } }

struct SealTarget: Identifiable, Hashable {
    let vault: String
    let account: String
    var id: String { vault + "/" + account }
}

func untilString(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm"
    return f.string(from: d)
}

// MARK: - Words for time

enum Words {
    static func left(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        let d = s / 86400, h = s % 86400 / 3600, m = s % 3600 / 60
        if d >= 2 { return "\(d) days" }
        if d == 1 { return h > 0 ? "1 day \(h) h" : "1 day" }
        if h > 0 { return "\(h) h \(m) min" }
        if m > 0 { return "\(m) min" }
        return "under a minute"
    }

    static func short(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s >= 86400 { return "\(s / 86400)d" }
        if s >= 3600 { return "\(s / 3600)h" }
        return "\(max(1, s / 60))m"
    }

    static func date(_ d: Date, year: Bool = false) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate(year ? "EEEEdMMMMyyyy" : "EEEEdMMMM")
        return f.string(from: d)
    }

    static func time(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        return f.string(from: d)
    }

    /// A length in its two biggest parts: "45 minutes", "1 hour 30 minutes", "3 days".
    static func length(_ seconds: Double) -> String {
        func of(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        let m = max(1, Int((seconds / 60).rounded())), h = Int((Double(m) / 60).rounded())
        func two(_ a: String, _ rest: Int, _ word: String) -> String { rest > 0 ? "\(a) \(of(rest, word))" : a }
        return m < 60 ? of(m, "minute") : m < 1440 ? two(of(m / 60, "hour"), m % 60, "minute") : two(of(h / 24, "day"), h % 24, "hour")
    }

    static func when(_ d: Date, year: Bool = false) -> String { "\(date(d, year: year)) at \(time(d))" }

    static func shortDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return f.string(from: d)
    }

    static func list(_ items: [String]) -> String {
        if items.count <= 1 { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}

// MARK: - Accounts and the mailboxes they use

extension VaultInfo {
    func platform(_ key: String) -> Platform { Platform.forAccount(key, accounts[key]) }
    func isMailbox(_ key: String) -> Bool { Platform.isMailbox(key, accounts[key]) }

    /// The ones everybody knows first, then the websites you added. Without the ones you took off the list.
    var socialKeys: [String] {
        let extra = accounts.keys.filter { !Platform.socialOrder.contains($0) && !isMailbox($0) && $0 != "tuta" }.sorted()
        return (Platform.socialOrder + extra).filter { accounts[$0]?.hidden != true }
    }

    /// Mailboxes on the list (Proton until you add your own).
    var mailboxKeys: [String] {
        let have = accounts.keys.filter { isMailbox($0) && $0 != "tuta" }.sorted { a, b in
            a == "proton" ? true : b == "proton" ? false : a < b
        }
        return have.isEmpty ? ["proton"] : have
    }

    func mailboxOf(_ social: String) -> String? {
        if let m = accounts[social]?.mailbox, mailboxKeys.contains(m) { return m }
        return mailboxKeys.first
    }

    func usersOf(_ mailbox: String) -> [String] { socialKeys.filter { mailboxOf($0) == mailbox } }

    /// "you@proton.me", or "your Proton Mail address" before the address is known.
    func mailboxText(_ key: String) -> String {
        let login = accounts[key]?.login ?? ""
        return login.isEmpty ? "your \(platform(key).label) address" : login
    }
}
