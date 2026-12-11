import AppKit
import UserNotifications
import SwiftTerm
import SwiftUI

@main
struct ClaudeDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = DeskModel()

    // The icon-writing run (make-app.sh) only draws a file and exits, so it doesn't count as a second copy.
    init() {
        // Opened from the Dock, Finder or at login, the app gets launchd's bare PATH, and a login shell
        // doesn't add ~/.local/bin (only an interactive one does), so `claude` wasn't found and no
        // session could start. Every shell the app runs inherits this.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        setenv("PATH", "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + path, 1)
        if !CommandLine.arguments.contains("--write-icon") { DeskState.claimOrQuit() }
    }

    var body: some Scene {
        WindowGroup("Claude Desk") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .commands {
            // Replaces File > New Window: one window only, ⌘N starts a session.
            CommandGroup(replacing: .newItem) {
                Button("New Session") { model.newSession() }
                    .keyboardShortcut("n", modifiers: .command)
                Button(model.splitShown == nil ? "Open Session Beside…" : "Close Split") { model.toggleSplit() }
                    .keyboardShortcut("d", modifiers: .command)
                Button("Go to Session…") { model.quickOpen = true }
                    .keyboardShortcut("p", modifiers: .command)
            }
        }
        Settings { SettingsView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    // Show the banner even while the app is in front (another tab may be the one waiting).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == "restart" {
            Task { @MainActor in DeskModel.shared?.restartAllOnNewVersion() }
        } else if let id = response.notification.request.content.userInfo["session"] as? String {
            Task { @MainActor in DeskModel.shared?.open(sessionId: id) }
        }
        done()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Coming back to the window counts as seeing the open tab.
        Task { @MainActor in
            if let model = DeskModel.shared, let id = model.selectedTab?.sessionId { model.seen(id) }
        }
    }

    private var snapshotSignal: DispatchSourceSignal?
    private var keepAwake: NSObjectProtocol?

    // Links like claudedesk://open/<session id> (from the review pages) open that session. Taken here, not
    // through SwiftUI, which would open a second window for each link.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openLink(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        Task { @MainActor in DeskModel.shared?.handle(link: text) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A SwiftPM binary isn't an .app bundle: ask for a Dock icon and focus explicitly.
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = AppIcon.image()
        Notify.setUp(delegate: self)
        // `ClaudeDesk --write-icon <file.png>` saves the icon (used to build the .app's icon file).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--write-icon"), i + 1 < args.count {
            AppIcon.writePNG(to: args[i + 1])
            exit(0)
        }
        NSApp.activate(ignoringOtherApps: true)
        // Like `caffeinate -i` with no time limit, for as long as the app runs: the Mac doesn't idle-sleep, so
        // sessions keep going while you're away (Claude's own caffeinate lasts 5 minutes and only while busy).
        // The screen still sleeps; closing the lid still sleeps the Mac. Ends when the app quits.
        keepAwake = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled,
                                                          reason: "Claude Desk keeps sessions running")

        // Debug hook: `kill -USR1 <pid>` writes the window to /tmp/claude-desk-snapshot.png.
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { Snapshot.save() }
        source.resume()
        snapshotSignal = source

    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum Snapshot {
    static let path = "/tmp/claude-desk-snapshot.png"

    static func save() {
        guard let window = NSApp.windows.first(where: \.isVisible), let view = window.contentView else { return }
        // Which view has the keyboard, for checking focus bugs from outside.
        FileHandle.standardError.write("first responder: \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none") \(((window.firstResponder as? NSTextView)?.delegate as? NSTextField)?.placeholderString ?? "")\n".data(using: .utf8)!)
        // A layer snapshot can't see Metal drawing: draw terminals with CoreGraphics for a moment.
        let terminals = allSubviews(of: view).compactMap { $0 as? TerminalView }
        FileHandle.standardError.write("terminals: \(terminals.count), shown: \(terminals.filter { !$0.isHiddenOrHasHiddenAncestor }.map { Int($0.frame.width) })\n".data(using: .utf8)!)
        terminals.forEach { try? $0.setUseMetal(false); $0.needsDisplay = true }
        view.displayIfNeeded()
        defer { terminals.forEach { try? $0.setUseMetal(true) } }

        guard let layer = view.layer else { return }
        let scale = window.backingScaleFactor, size = view.bounds.size
        guard let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.scaleBy(x: scale, y: scale)
        if view.isFlipped {  // SwiftUI's view draws top-down
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.setFillColor(Theme.background.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        layer.render(in: context)
        guard let image = context.makeImage() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: path))
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(allSubviews)
    }
}
