// One open tab: a terminal running `claude attach <id>`. The session itself lives in Claude's
// background daemon, so closing the tab (or the app) only detaches; the session keeps running.
import AppKit
import UniformTypeIdentifiers
import SwiftTerm
import SwiftUI

final class DeskTerminalView: LocalProcessTerminalView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { try? setUseMetal(true) }  // GPU drawing smooths glyphs, like Ghostty's font-thicken
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
    }

    // A clicked path to a file (e.g. "/Users/me/Downloads/report.html." at the end of a sentence) opens it;
    // SwiftTerm's own check only takes URLs with a scheme. Apps and programs are shown in Finder, not run.
    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        guard let file = Self.localFile(request.link, folder: folder, exists: { FileManager.default.fileExists(atPath: $0) }) else {
            return super.requestOpenLink(source: source, request: request)
        }
        let runnable = file.pathExtension == "app" || FileManager.default.isExecutableFile(atPath: file.path)
            && !((try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
        if runnable { return NSWorkspace.shared.activateFileViewerSelecting([file]) }
        // Text and code open in Zed (to read or edit); HTML, images, PDFs keep their usual app.
        if Self.isText(file), let zed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.zed.Zed") {
            // A ":42" or ":42:7" in the link opens the file at that line, through Zed's own command-line tool.
            if let line = Self.lineSuffix(request.link) {
                let cli = zed.appendingPathComponent("Contents/MacOS/cli")
                if (try? Process.run(cli, arguments: [file.path + line])) != nil { return }
            }
            return NSWorkspace.shared.open([file], withApplicationAt: zed, configuration: NSWorkspace.OpenConfiguration())
        }
        NSWorkspace.shared.open(file)
    }

    /// Code files macOS doesn't know as text (no app on this Mac declares them).
    nonisolated static let codeExtensions: Set<String> = ["go", "rs", "ts", "tsx", "jsx", "toml", "proto", "sql", "tf", "hcl",
                                              "kt", "gradle", "env", "lock", "mod", "sum", "tpl", "jsonl", "ini", "cfg"]

    nonisolated static func isText(_ file: URL) -> Bool {
        let ext = file.pathExtension.lowercased()
        if codeExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .text) && !type.conforms(to: .html)
    }

    /// The folder the terminal's session works in: links Claude writes are often relative to it.
    var folder: String?

    /// The existing file a link names: an absolute or ~ path (or file:// URL), or a path inside `folder`
    /// (Claude's "work-docs/plans/x.md" reaches us as "/work-docs/plans/x.md"), with trailing sentence
    /// punctuation and a :line or :line:column suffix dropped when the path only exists without them.
    nonisolated static func localFile(_ link: String, folder: String? = nil, exists: (String) -> Bool) -> URL? {
        var path = link.hasPrefix("file://") ? (URL(string: link)?.path ?? "") : link
        if path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        guard !path.isEmpty, !path.contains("://") else { return nil }
        let trimmed = String(path.reversed().drop { ".,;:!?)]}'\"`".contains($0) }.reversed())
        var forms = [path, trimmed]
        if let range = trimmed.range(of: #"(:\d+){1,2}$"#, options: .regularExpression) {
            forms.append(String(trimmed[..<range.lowerBound]))
        }
        var tries = forms.filter { $0.hasPrefix("/") }
        if let folder {
            tries += forms.map { folder + "/" + ($0.hasPrefix("/") ? String($0.dropFirst()) : $0) }
        }
        return tries.first(where: exists).map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// The ":42" or ":42:7" at the end of a link (trailing sentence punctuation ignored), if any.
    nonisolated static func lineSuffix(_ link: String) -> String? {
        let trimmed = String(link.reversed().drop { ".,;!?)]}'\"`".contains($0) }.reversed())
        return trimmed.range(of: #"(:\d+){1,2}$"#, options: .regularExpression).map { String(trimmed[$0]) }
    }

    // Dropping files or folders pastes their paths at the cursor, spaces and quotes escaped, as Ghostty does.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pasteboard = sender.draggingPasteboard
        return pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            paste(urls.map { Self.kept($0) })
            return true
        }
        // The screenshot preview (and some apps) hand over a promise: the file is written on request.
        guard let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
                as? [NSFilePromiseReceiver], !promises.isEmpty else { return false }
        var received: [URL] = []
        let group = DispatchGroup()
        for promise in promises {
            promise.fileNames.forEach { _ in group.enter() }
            promise.receivePromisedFiles(atDestination: Self.dropFolder(), options: [:], operationQueue: .main) { url, error in
                if error == nil { received.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { if !received.isEmpty { self.paste(received) } }
        return true
    }

    private func paste(_ urls: [URL]) {
        // Sent as a paste (bracketed): Claude turns a pasted image path into an attached image,
        // while typed text stays a plain path. Claude and zsh both turn on bracketed paste.
        let text = "\u{1b}[200~" + urls.map { Self.escaped($0.path) }.joined(separator: " ") + " \u{1b}[201~"
        send(data: ArraySlice(Array(text.utf8)))
        window?.makeFirstResponder(self)
    }

    /// A file dropped from a temporary folder (the screenshot preview's drag) can be gone by the time
    /// Claude reads it, and a missing image comes in as plain text. Such files are copied somewhere
    /// that lasts first; anything else keeps its own path.
    static func kept(_ url: URL, tempRoot: String = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path,
                     into folder: URL = dropFolder()) -> URL {
        var isFolder: ObjCBool = false
        let path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(tempRoot), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder),
              !isFolder.boolValue else { return url }
        let copy = folder.appendingPathComponent(UUID().uuidString.prefix(8) + "-" + url.lastPathComponent)
        return (try? FileManager.default.copyItem(at: url, to: copy)) != nil ? copy : url
    }

    /// Kept drops live in the user's own temp folder (cleared on restart), outside the system's
    /// short-lived TemporaryItems.
    static func dropFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-desk-drops")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func escaped(_ path: String) -> String {
        var out = ""
        for ch in path {
            if " \\'\"()[]{}&;!$`*?<>|#~".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    /// Makes Claude redraw the whole screen: shrink the window size by one row, then put it back.
    /// Each change sends SIGWINCH, and Claude repaints everything (including the input box) for the real size.
    // Showing a hidden tab: rebuild its GPU surface so it draws the whole screen from what the terminal
    // holds, in case nothing new arrives (an idle session). Local only; Claude isn't asked to repaint.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        guard window != nil else { return }
        try? setUseMetal(false)
        try? setUseMetal(true)
    }

    /// Only needed once, after the first attach: later size changes already reach Claude by themselves,
    /// and nudging on every tab switch made the screen jump.
    private var redrawn = false

    func redrawOnce() {
        guard !redrawn else { return }
        redrawn = true
        redraw()
    }

    func redraw() {
        guard let fd = process?.childfd, fd >= 0 else { return }
        var size = winsize()
        guard ioctl(fd, TIOCGWINSZ, &size) == 0, size.ws_row > 2 else { return }
        var smaller = size
        smaller.ws_row -= 1
        _ = ioctl(fd, TIOCSWINSZ, &smaller)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { _ = ioctl(fd, TIOCSWINSZ, &size) }
    }

    // Claude reports progress while working; SwiftTerm draws it as a bar in the system blue. The bar is
    // made when the first report arrives, so tint it then: Claude orange, like the tab spinner.
    override func progressReport(source: TerminalView, report: Terminal.ProgressReport) {
        super.progressReport(source: source, report: report)
        progressBarColor = Theme.accent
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
    @Published var showShell = false {
        didSet { Task { @MainActor in DeskModel.shared?.saveWorkspace() } }   // remembered for next launch
    }
    /// The session stopped by itself (not closed here): the tab stays, offering to resume it.
    @Published var ended = false
    @Published var endReason: String?   // why it stopped, from Claude's background-service log
    var closedHere = false
    var onExit: (() -> Void)?
    private var shellWatcher: ShellWatcher?

    init(sessionId: String, shortId: String, title: String, cwd: String) {
        self.sessionId = sessionId
        self.shortId = shortId
        self.title = title
        self.cwd = cwd
        terminal = DeskTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        terminal.folder = cwd
        super.init()
        terminal.processDelegate = self
        Self.style(terminal)
        terminal.startProcess(executable: "/bin/zsh", args: ["-lc", "exec claude attach \(shortId)"],
                              environment: Self.environment, currentDirectory: cwd)
    }

    static func style(_ view: DeskTerminalView) {
        view.font = NSFont(name: "MesloLGS NF", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
        Theme.apply(to: view)
        // Links underline on hover and open on a plain click (the default wants ⌘ held).
        view.linkHighlightMode = .hover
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
            view.folder = cwd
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
        closedHere = true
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
    var visible = true

    func makeNSView(context: Context) -> NSView {
        let container = TerminalContainer()
        install(in: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if view.superview !== container { install(in: container) }
        // Hidden, not removed: it keeps its size, and showing it again needs no repaint.
        if container.isHidden == visible {
            container.isHidden = !visible
            if visible { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        }
    }

    private func install(in container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        container.addSubview(view)
        container.needsLayout = true
        container.isHidden = !visible
        if visible { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        // Once a fresh attach has its real size, have Claude repaint: it can otherwise keep a screen
        // drawn for the starting size, with the input box missing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { view.redrawOnce() }
    }
}

/// Sizes the terminal to fill it, but never to a near-zero size (a view being swapped out briefly
/// has no room), which would make Claude draw a tiny screen.
final class TerminalContainer: NSView {
    override func layout() {
        super.layout()
        guard bounds.width > 60, bounds.height > 60, let view = subviews.first, view.frame != bounds else { return }
        view.frame = bounds
    }
}
