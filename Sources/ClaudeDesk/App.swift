import AppKit
import SwiftTerm
import SwiftUI

@main
struct ClaudeDeskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = DeskModel()

    var body: some Scene {
        WindowGroup("Claude Desk") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1000, minHeight: 600)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var snapshotSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A SwiftPM binary isn't an .app bundle: ask for a Dock icon and focus explicitly.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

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
        // A layer snapshot can't see Metal drawing: draw terminals with CoreGraphics for a moment.
        let terminals = allSubviews(of: view).compactMap { $0 as? TerminalView }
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
