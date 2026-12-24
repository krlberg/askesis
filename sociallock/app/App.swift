// Askesis: a native Mac app for stepping away from quick, easy distractions (the SocialLock engine).
//
// The window is SwiftUI. Every real action (sealing, the clipboard, opening on
// the date) goes through a private pipe to `social-lock bridge`, the Python engine. Nothing listens
// on the network, except while an iPhone or iPad is picking up a lock (at most 10 minutes, see phone.py). What the Mac tab
// locks is blocked by a separate background service (macguard.py).
//
// Build: see appbuild.py (swiftc, no Xcode project, no downloads).

import AppKit
import SwiftUI

@main
struct AskesisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("Askesis", id: "main") {
            RootView()
                .environmentObject(delegate.model)
                .onAppear { delegate.model.start() }
        }
        .defaultSize(width: 640, height: 760)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .commands {
            CommandGroup(replacing: .newItem) {
                // Menu commands don't follow the app's state, so this is always enabled; with nothing to
                // archive, the app just says so.
                Button("Open Archive") { delegate.model.openArchive() }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Start Over…") { delegate.model.askStartOver = true }
            }
            CommandGroup(after: .appSettings) {
                Button("Lock Askesis") { delegate.model.lock() }.keyboardShortcut("l", modifiers: [.command, .control])
            }
            CommandGroup(after: .pasteboard) {
                Button("Clear Clipboard Now") { delegate.model.clearClipboard() }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)  // pencil on white paper, in Dark Mode too
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        model.authenticate()
    }

    // Nothing needs to run in the background: closing the window quits. Date reminders are scheduled with
    // macOS and arrive anyway; a puzzle seal has its own small solver that stops when it's done.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }
    func applicationDidResignActive(_ notification: Notification) { model.appResigned() }
    func applicationDidBecomeActive(_ notification: Notification) { model.appActivated() }
}
