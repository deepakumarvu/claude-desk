// One open tab: a terminal running `claude attach <id>`. The session itself lives in Claude's
// background daemon, so closing the tab (or the app) only detaches; the session keeps running.
import AppKit
import SwiftTerm
import SwiftUI

final class DeskTerminalView: LocalProcessTerminalView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { try? setUseMetal(true) }  // GPU drawing smooths glyphs, like Ghostty's font-thicken
    }

    // A click must give the terminal the keyboard; SwiftTerm doesn't take it itself.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }
}

final class SessionTab: NSObject, ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    let id = UUID()
    let sessionId: String
    let shortId: String
    @Published var title: String
    let cwd: String
    let terminal: DeskTerminalView
    /// Plain shell beside the session, started on first use; hiding it keeps it running.
    @Published var shell: DeskTerminalView?
    @Published var showShell = false
    var onExit: (() -> Void)?
    private var shellWatcher: ShellWatcher?

    init(sessionId: String, shortId: String, title: String, cwd: String) {
        self.sessionId = sessionId
        self.shortId = shortId
        self.title = title
        self.cwd = cwd
        terminal = DeskTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        terminal.processDelegate = self
        Self.style(terminal)
        terminal.startProcess(executable: "/bin/zsh", args: ["-lc", "exec claude attach \(shortId)"],
                              environment: Self.environment, currentDirectory: cwd)
    }

    static func style(_ view: DeskTerminalView) {
        view.font = NSFont(name: "MesloLGS NF", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        Theme.apply(to: view)
    }

    static var environment: [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// Shows or hides the shell above the details (starting it the first time).
    func toggleShell() {
        if shell == nil {
            let view = DeskTerminalView(frame: NSRect(x: 0, y: 0, width: 500, height: 600))
            Self.style(view)
            let watcher = ShellWatcher { [weak self] in self?.shell = nil; self?.showShell = false }
            view.processDelegate = watcher
            shellWatcher = watcher
            view.startProcess(executable: "/bin/zsh", args: ["-l"], environment: Self.environment, currentDirectory: cwd)
            shell = view
        }
        showShell.toggle()
    }

    /// Detach: ends only the `claude attach` client. The side shell is closed with the tab.
    func close() {
        shell?.terminate()
        terminal.terminate()
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { self.onExit?() }
    }
}

/// Closes the side shell when it exits (`exit`, Ctrl+D).
final class ShellWatcher: NSObject, LocalProcessTerminalViewDelegate {
    let onExit: () -> Void
    init(onExit: @escaping () -> Void) { self.onExit = onExit }
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { self.onExit() }
    }
}

/// Shows a terminal view and gives it the keyboard.
struct TerminalHost: NSViewRepresentable {
    let view: DeskTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { install(in: container) }
    }

    private func install(in container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}
