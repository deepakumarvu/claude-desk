import AppKit
import Foundation
import SwiftUI

@MainActor
final class DeskModel: ObservableObject {
    @Published var sessions: [SessionInfo] = [] { didSet { roots = nil } }
    @Published var running: [String: RunningSession] = [:] { didSet { updateOwl() } }   // by session id
    @Published var state = DeskState.load() { didSet { roots = nil } }
    @Published var tabs: [SessionTab] = [] { didSet { saveWorkspace() } }
    @Published var selectedTabId: UUID? { didSet { saveWorkspace() } }
    @Published var details: SessionDetails?
    @Published var branch: String?
    /// Per open tab: how full the context is (percent) and the worktree the session works in, if any.
    @Published var contextPercent: [String: Int] = [:]
    @Published var worktrees: [String: String] = [:]
    /// Per open tab: the folder the session moved to, when it's not the one the tab started in.
    @Published var movedTo: [String: String] = [:]
    @Published var message: String?
    /// The ⌘P box was opened with ⌘D: the session picked opens beside the current one.
    @Published var quickOpenBeside = false
    /// A session being opened beside a tab: the split is made once its tab exists.
    private var pendingBeside: (left: UUID, sessionId: String)?
    @Published var search = "" { didSet { searchPick = 0; listPick = nil } }
    @Published var quickOpen = false {
        // Closing the ⌘P box removes its text field, which takes the keyboard with it. Hand it to the
        // shown session once the box is gone (a new tab focuses itself when its terminal is added).
        didSet {
            guard oldValue, !quickOpen else { return }
            quickOpenBeside = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard !self.quickOpen, let tab = self.selectedTab, !tab.ended else { return }
                tab.terminal.window?.makeFirstResponder(tab.terminal)
            }
        }
    }
    @Published var pastTitles: [String: [String]] = [:]   // by session id, for search
    private var refreshing = false
    // Hiding a side pane can drop the keyboard (the window relays out): hand it back to the session.
    @Published var showRightColumn = true { didSet { saveWorkspace(); if !showRightColumn { focusSession() } } }
    @Published var showSidebar = true { didSet { saveWorkspace(); if !showSidebar { focusSession() } } }
    /// Row picked with ↑/↓ in the sidebar search results.
    @Published var searchPick = 0
    /// The sidebar row picked with ↑/↓ while the search box is empty (a session id).
    @Published var listPick: String?
    /// Background sessions still on the version they started with after an update: id → that version.
    @Published var oldVersions: [String: String] = [:]
    /// Memory each running background session uses, its tools and MCP servers included (bytes).
    @Published var memory: [String: UInt64] = [:]
    private var lastInstalled: String?   // the Claude binary `claude` pointed at on the last check
    /// macOS says memory is critical: Claude's background service stops idle sessions then
    /// (its log: "bg retire …: settled, idle 4h [low memory]"). "Warning" alone is common and not shown.
    @Published var memoryLow = false

    /// Split view: two tabs side by side. Shown while either of them is the current tab.
    struct SplitPair: Equatable { let left: UUID, right: UUID }
    @Published var split: SplitPair? { didSet { saveWorkspace() } }
    @Published var splitWidth: CGFloat?   // the left pane's width; nil = half
    var splitShown: SplitPair? {
        guard let split, let id = selectedTabId, [split.left, split.right].contains(id) else { return nil }
        return split
    }

    /// Show `tab` to the right of the current one; the keyboard goes to it.
    func openBeside(_ tab: SessionTab) {
        guard let current = selectedTab, current.id != tab.id else { return }
        split = SplitPair(left: current.id, right: tab.id)
        select(tab)
    }

    /// ⌘D: pick a session (the ⌘P box) to show beside the current one, or close the split.
    func toggleSplit() {
        if splitShown != nil { split = nil; return }
        guard selectedTab != nil else { return }
        quickOpenBeside = true
        quickOpen = true
    }

    /// Open `session` to the right of the current tab: its tab if open, else it's opened first.
    func openBeside(_ session: SessionInfo) {
        guard let left = selectedTab, left.sessionId != session.id else { return open(session) }
        if let tab = tabs.first(where: { $0.sessionId == session.id }) { return openBeside(tab) }
        pendingBeside = (left.id, session.id)
        open(session)
    }
    private var memoryWatch: DispatchSourceMemoryPressure?
    /// What's being dragged in the sidebar: "session:<id>" or "project:<name>".
    var dragging: String?
    @Published var rightWidth: CGFloat = 340
    @Published var sidebarWidth: CGFloat = 250
    @Published var shellHeight: CGFloat = 380
    /// True until last time's tabs are back: no saving the (still empty) tab list over them before then.
    private var restoring = true

    var selectedTab: SessionTab? { tabs.first { $0.id == selectedTabId } }

    /// Background sessions that finished a turn while you weren't looking at them.
    @Published var waiting: Set<String> = [] {
        didSet { NSApp.dockTile.badgeLabel = waiting.isEmpty ? nil : "\(waiting.count)"; updateOwl() }
    }

    /// For the notification click handler in AppDelegate.
    static weak var shared: DeskModel?

    init() {
        // The level at launch (1 normal, 2 warning, 4 critical); the watch below only reports changes.
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 { memoryLow = level >= 4 }
        let watch = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        watch.setEventHandler { [weak self, weak watch] in
            guard let self, let event = watch?.data else { return }
            self.memoryLow = event.contains(.critical)
        }
        watch.resume()
        memoryWatch = watch
        refresh()
        DeskModel.shared = self
        message = DeskState.loadProblem
        // `ClaudeDesk --open <session id>` opens that session on launch; `--search <words>` fills the search box.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--search"), i + 1 < args.count { search = args[i + 1] }
        let workspace = state.workspace ?? Workspace()
        rightWidth = workspace.rightWidth
        sidebarWidth = workspace.sidebarWidth ?? 250
        shellHeight = workspace.shellHeight
        showRightColumn = workspace.showRightColumn
        showSidebar = workspace.showSidebar ?? true
        restore(workspace)
        if let i = args.firstIndex(of: "--open"), i + 1 < args.count {
            let id = args[i + 1]
            Task.detached {
                let session = Claude.allSessions().first { $0.id.hasPrefix(id) }
                let running = Claude.running()
                await MainActor.run {
                    self.setRunning(running)
                    if let session { self.open(session) } else { self.message = "No session \(id)" }
                }
            }
        }
        // Check every 4 s while the app is in front, every 16 s behind other apps. "Your turn" still
        // works in the background: a finished turn is caught from the transcript's new messages.
        var ticks = 0
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            Task { @MainActor in
                ticks += 1
                if NSApp.isActive || ticks % 4 == 0 { self.refresh() }
            }
        }
        // A click anywhere inside a terminal (including SwiftTerm's inner views) gives it the keyboard.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            var view = event.window?.contentView?.hitTest(event.locationInWindow)
            while let current = view, !(current is DeskTerminalView) { view = current.superview }
            if let terminal = view {
                event.window?.makeFirstResponder(terminal)
                // In split view, clicking the other pane makes its tab the current one.
                MainActor.assumeIsolated {
                    if let tab = self.tabs.first(where: { $0.terminal === terminal }), tab.id != self.selectedTabId {
                        self.select(tab)
                    }
                }
            }
            return event
        }
        // Ctrl+Tab / Ctrl+Shift+Tab: next / previous tab, wrapping around. Caught before the
        // terminal sees the key, so it works while typing in a session.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if MainActor.assumeIsolated({ self.searchKey(event) }) { return nil }
            // Return in a session: check its status a few times right away, so the spinner starts
            // without waiting for the next 4-second check.
            if event.keyCode == 36 || event.keyCode == 76 {
                MainActor.assumeIsolated {
                    if let responder = event.window?.firstResponder as? DeskTerminalView,
                       self.tabs.contains(where: { $0.terminal === responder }) { self.checkStatusSoon() }
                }
            }
            // ⌘⌫ in a terminal: delete to the start of the line (Ctrl+U), as Ghostty does.
            if mods == .command, event.keyCode == 51,
               let terminal = event.window?.firstResponder as? DeskTerminalView {
                MainActor.assumeIsolated { terminal.send(data: [0x15]) }
                return nil
            }
            // ⌘← / ⌘→ in a terminal: start / end of the line (Ctrl+A / Ctrl+E), as Ghostty does. Arrow keys
            // also carry the function-key and keypad flags.
            if mods.subtracting([.function, .numericPad]) == .command, event.keyCode == 123 || event.keyCode == 124,
               let terminal = event.window?.firstResponder as? DeskTerminalView {
                MainActor.assumeIsolated { terminal.send(data: [event.keyCode == 123 ? 0x01 : 0x05]) }
                return nil
            }
            // ⌘W closes the open tab (asking keep or stop), not the window.
            if mods == .command, event.charactersIgnoringModifiers == "w",
               MainActor.assumeIsolated({ event.window === self.selectedTab?.terminal.window }),
               let tab = MainActor.assumeIsolated({ self.selectedTab }) {
                DispatchQueue.main.async { self.closeAsking(tab) }
                return nil
            }
            guard event.keyCode == 48, mods.contains(.control), !mods.contains(.command),
                  !mods.contains(.option) else { return event }
            MainActor.assumeIsolated { self.switchTab(by: mods.contains(.shift) ? -1 : 1) }
            return nil
        }
        // Coming back to the window: hand the keyboard back to the open tab's terminal.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            Task { @MainActor in
                guard let window = note.object as? NSWindow, window.firstResponder === window,
                      let terminal = self.selectedTab?.terminal, terminal.window === window else { return }
                window.makeFirstResponder(terminal)
            }
        }
    }

    // MARK: - workspace

    /// Reopen last time's tabs: attach to sessions still running, resume the others in the background.
    private func restore(_ workspace: Workspace) {
        guard !workspace.openTabs.isEmpty else { restoring = false; focusAtLaunch(); return }
        Task.detached {
            let all = Claude.allSessions()
            let first = Claude.running()
            var waited = false
            // Sessions about to be resumed (after a restart of the Mac) need the local MCP servers up first.
            if !Set(first.compactMap(\.sessionId)).isSuperset(of: workspace.openTabs) {
                let config = (try? Data(contentsOf: Claude.home.appendingPathComponent(".claude.json"))) ?? Data()
                let ports = LocalServers.ports(config: config)
                if !ports.allSatisfy(LocalServers.isUp) {
                    await MainActor.run { self.message = "Waiting for your MCP servers…" }
                    await LocalServers.waitUntilUp(ports, limit: 60)
                    await MainActor.run { self.message = nil }
                    waited = true
                }
            }
            let running = waited ? Claude.running() : first
            await MainActor.run {
                self.setRunning(running)
                for id in workspace.openTabs {
                    if let session = all.first(where: { $0.id == id }) {
                        self.open(session)
                    } else if let live = running.first(where: { $0.sessionId == id }), let short = live.id {
                        // A session with no messages yet has no transcript, only a running entry.
                        self.addTab(sessionId: id, shortId: short, title: self.state.meta(id).name ?? "New session",
                                    cwd: live.cwd ?? Claude.devFolder)
                    }
                }
                self.selectedTabId = self.tabs.first { $0.sessionId == workspace.selected }?.id ?? self.tabs.first?.id
                // The split view that was open comes back.
                if let ids = workspace.split, ids.count == 2,
                   let left = self.tabs.first(where: { $0.sessionId == ids[0] }),
                   let right = self.tabs.first(where: { $0.sessionId == ids[1] }) {
                    self.split = SplitPair(left: left.id, right: right.id)
                    self.splitWidth = workspace.splitWidth.map { CGFloat($0) }
                }
                self.restoring = false
                // Side terminals that were open come back (a fresh shell in the session's folder).
                for tab in self.tabs where (workspace.shellTabs ?? []).contains(tab.sessionId) && !tab.showShell {
                    tab.toggleShell()
                }
                // `--shell` / `--quick-open` open the side terminal / ⌘P box at launch (for checking the layout).
                if CommandLine.arguments.contains("--shell") { self.selectedTab?.toggleShell() }
                if CommandLine.arguments.contains("--quick-open") { self.quickOpen = true }
                self.focusAtLaunch()
            }
        }
    }

    /// At launch the keyboard goes to the open session, or to the sidebar search when no tab is open.
    func focusSession() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard !self.quickOpen, let tab = self.selectedTab, !tab.ended else { return }
            tab.terminal.window?.makeFirstResponder(tab.terminal)
        }
    }

    private func focusAtLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !self.quickOpen else { return }
            if let tab = self.selectedTab, !tab.ended {
                tab.terminal.window?.makeFirstResponder(tab.terminal)
            } else {
                SearchField.focus()
            }
        }
    }

    func saveWorkspace() {
        guard !restoring else { return }
        state.workspace = Workspace(openTabs: tabs.map(\.sessionId), selected: selectedTab?.sessionId,
                                    rightWidth: rightWidth, shellHeight: shellHeight, showRightColumn: showRightColumn,
                                    showSidebar: showSidebar ? nil : false, sidebarWidth: sidebarWidth,
                                    shellTabs: tabs.filter(\.showShell).map(\.sessionId),
                                    split: split.flatMap { pair in
                                        let ids = [pair.left, pair.right].compactMap { id in tabs.first { $0.id == id }?.sessionId }
                                        return ids.count == 2 ? ids : nil
                                    },
                                    splitWidth: splitWidth.map(Double.init))
        state.save()
    }

    // MARK: - reading

    func refresh() {
        guard !refreshing else { return }   // a slow first scan must not pile up
        refreshing = true
        let detailsFile = selectedTab.flatMap { tab in sessions.first { $0.id == tab.sessionId }?.file }
        let cwd = selectedTab?.cwd
        let forTab = selectedTabId
        let tabFolders = Dictionary(tabs.map { ($0.sessionId, $0.cwd) }, uniquingKeysWith: { a, _ in a })
        Task.detached {
            let sessions = Claude.allSessions()
            let running = Claude.running()
            let automated = Claude.automatedIds()
            // Background sessions' last reply, shown under each in the Background list.
            let replies = Dictionary(sessions.filter { automated.contains($0.id) }.compactMap { s in
                Claude.lastReply(s.file).map { (s.id, $0) }
            }, uniquingKeysWith: { a, _ in a })
            // Background runs that stopped without a single tool call: they did nothing.
            let live = Set(running.compactMap(\.sessionId))
            let idle = Set(sessions.filter { automated.contains($0.id) && !live.contains($0.id) }
                .filter { !Claude.madeToolCalls($0.file) }.map(\.id))
            let details = detailsFile.map(Claude.details(of:))
            // Every open tab's transcript (read once, then only what was added).
            var percents: [String: Int] = [:], trees: [String: String] = [:], moved: [String: String] = [:]
            for s in sessions {
                guard let tabFolder = tabFolders[s.id] else { continue }
                let d = Claude.details(of: s.file)
                // Claude's own figure (the status line saves it; its limit can be under the model's full
                // window), else worked out from the tokens.
                if let saved = Claude.savedContextPercent(s.id) {
                    percents[s.id] = saved
                } else if let used = d.contextTokens, let model = d.model {
                    percents[s.id] = Int((min(Double(used) / Double(ModelName.window(model)), 1) * 100).rounded())
                }
                if let cwd = d.cwd {
                    if let tree = Claude.worktreeName(cwd) { trees[s.id] = tree }
                    else if let folder = Claude.movedFolder(cwd, from: tabFolder) { moved[s.id] = folder }
                }
            }
            let tabPercents = percents, tabTrees = trees, tabMoved = moved
            let branch = cwd.map { Claude.shell("git branch --show-current 2>/dev/null", in: $0) }
            // A new or forked session has no transcript until its first message: list it from the running list.
            let listed = Set(sessions.map(\.id))
            let unsaved = running.compactMap { r -> SessionInfo? in
                guard r.kind == "background", let id = r.sessionId, !listed.contains(id) else { return nil }
                let started = Date(timeIntervalSince1970: (r.startedAt ?? 0) / 1000)
                return SessionInfo(id: id, title: "New session", cwd: r.cwd ?? Claude.devFolder, modified: started,
                                   file: Claude.projects.appendingPathComponent("unsaved/\(id).jsonl"), started: started)
            }
            await MainActor.run {
                self.refreshing = false
                if self.automatedIds != automated { self.automatedIds = automated }
                if self.lastReplies != replies { self.lastReplies = replies }
                if self.idleRuns != idle { self.idleRuns = idle }
                if self.contextPercent != tabPercents { self.contextPercent = tabPercents }
                if self.worktrees != tabTrees { self.worktrees = tabTrees }
                if self.movedTo != tabMoved { self.movedTo = tabMoved }
                self.sessions = unsaved + sessions
                self.setRunning(running)
                let all = self.sessions
                Task.detached(priority: .background) {
                    let past = Dictionary(all.map { ($0.id, Claude.pastTitles($0)) }, uniquingKeysWith: { a, _ in a })
                    // The first pass reads every transcript once; give the memory it freed back to macOS
                    // (the allocator otherwise keeps a few hundred MB around). Later passes read almost nothing.
                    malloc_zone_pressure_relief(nil, 0)
                    await MainActor.run { self.pastTitles = past }
                }
                // Tabs follow renames made inside the session (/rename) or by Claude.
                for tab in self.tabs {
                    if let session = self.sessions.first(where: { $0.id == tab.sessionId }),
                       tab.title != self.title(session) {
                        tab.title = self.title(session)
                    }
                }
                // A tab switch during this refresh has already shown the new tab's details: don't
                // put the old tab's back.
                if self.selectedTabId == forTab {
                    self.details = details
                    self.branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }

    /// Last message time per session at the previous check, to catch turns shorter than one check.
    private var lastActivity: [String: Date] = [:]

    /// Sessions whose turn is over but that still have a background job running (Claude calls them busy).
    @Published var jobRunning: Set<String> = [] { didSet { updateOwl() } }

    func checkStatusSoon() {
        for delay in [0.6, 1.5, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                Task.detached {
                    let running = Claude.running()
                    await MainActor.run { self.setRunning(running) }
                }
            }
        }
    }

    /// Claude is working on a turn right now (not just a job left running).
    enum StatusMark: Equatable { case working, asking, job(yourTurn: Bool), yourTurn, idle }

    /// The one mark a running session gets, from what Claude reports plus the transcript:
    /// "busy" with the turn still going is working; "busy" after the turn ended is a background job
    /// it left running; "waiting" is a permission prompt; anything else is idle (or your turn).
    /// nil when the session isn't running.
    nonisolated static func mark(status: String?, turnEnded: Bool, yourTurn: Bool) -> StatusMark? {
        switch status {
        case nil: return nil
        case "busy": return turnEnded ? .job(yourTurn: yourTurn) : .working
        case "waiting": return .asking
        default: return yourTurn ? .yourTurn : .idle
        }
    }

    func mark(_ id: String) -> StatusMark? {
        Self.mark(status: running[id]?.status, turnEnded: jobRunning.contains(id), yourTurn: waiting.contains(id))
    }

    func isWorking(_ id: String) -> Bool { mark(id) == .working }

    /// The Dock owl is awake while a session works, runs a job, asks or waits for you; else it dozes.
    private(set) var owlAwake: Bool?
    func updateOwl() {
        let awake = !waiting.isEmpty || running.keys.contains { id in
            switch mark(id) { case .working, .asking, .job: return true; default: return false }
        }
        guard awake != owlAwake else { return }
        owlAwake = awake
        NSApp.applicationIconImage = AppIcon.image(awake: awake)
    }
    func isAsking(_ id: String) -> Bool { mark(id) == .asking }

    private func setRunning(_ list: [RunningSession]) {
        let wasWorking = Set(running.keys.filter(isWorking))
        running = Dictionary(list.compactMap { r in r.sessionId.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        let files = Dictionary(sessions.map { ($0.id, $0.file) }, uniquingKeysWith: { a, _ in a })
        jobRunning = Set(running.filter { $0.value.status == "busy" }.keys.filter { id in
            files[id].map(Claude.turnEnded) ?? false
        })
        let activity = Dictionary(sessions.map { ($0.id, $0.modified) }, uniquingKeysWith: { a, _ in a })
        for (id, now) in running where now.kind == "background" {
            if isWorking(id) {
                waiting.remove(id)
                continue
            }
            // The turn ended since the last check: it was busy then, or (a turn shorter than one check)
            // it was idle both times but wrote new messages in between.
            let wasBusy = wasWorking.contains(id)
            let wroteSince = lastActivity[id].map { old in activity[id].map { $0 > old } ?? false } ?? false
            let watching = NSApp.isActive && selectedTab?.sessionId == id
            if (wasBusy || wroteSince || isAsking(id)), !watching, !waiting.contains(id), !isAutomated(id) {
                waiting.insert(id)
                Notify.waiting(sessionId: id, title: sessions.first { $0.id == id }.map(title) ?? "Claude session",
                               asking: isAsking(id))
            }
        }
        lastActivity = activity
        stopIdleBackground(activity)
        let installed = Claude.installedBinary()
        oldVersions = running.reduce(into: [:]) { result, entry in
            guard entry.value.kind == "background", let pid = entry.value.pid, let installed,
                  let binary = Claude.binary(of: pid),
                  let old = Claude.oldVersion(running: binary, installed: installed) else { return }
            result[entry.key] = old
        }
        memory = running.compactMapValues { $0.kind == "background" ? $0.pid.map(Claude.memory(of:)) : nil }
        // Claude was updated while the app runs: say so once, with a button to restart the idle ones.
        if let installed, let before = lastInstalled, before != installed, !oldVersions.isEmpty {
            Notify.updated(version: Claude.version(of: installed) ?? URL(fileURLWithPath: installed).lastPathComponent,
                           oldCount: oldVersions.count)
        }
        if installed != nil { lastInstalled = installed }
        restartQuietOnNewVersion()
        waiting = waiting.filter { running[$0] != nil }   // stopped sessions don't wait
    }

    /// ⌘T: opens the right panel with the current tab's terminal; with the terminal on screen, closes the panel.
    /// The terminal keeps running either way. Looks the tab up when pressed: a shortcut on a button that was
    /// handed its tab kept acting on the first one, so other tabs got the panel without a terminal.
    func toggleTerminalPanel() {
        guard let tab = selectedTab else { return }
        let open = Self.opensTerminal(shellOn: tab.showShell, panelOpen: showRightColumn)
        if tab.showShell != open { tab.toggleShell() }
        showRightColumn = open
    }

    /// A terminal that is on but behind a closed panel isn't on screen, so ⌘T opens it.
    nonisolated static func opensTerminal(shellOn: Bool, panelOpen: Bool) -> Bool { !(shellOn && panelOpen) }

    /// ⌘J: the next session waiting for you (open tabs in tab order first). Opening it clears its mark,
    /// so pressing again goes on to the one after.
    func goToNextWaiting() {
        guard let id = Self.nextWaiting(tabOrder: tabs.map(\.sessionId), waiting: waiting) else {
            message = "No session is waiting for you."
            return
        }
        open(sessionId: id)
    }

    nonisolated static func nextWaiting(tabOrder: [String], waiting: Set<String>) -> String? {
        tabOrder.first(where: waiting.contains) ?? waiting.sorted().first
    }

    /// Looking at a session clears its "waiting" mark.
    func seen(_ sessionId: String) {
        guard waiting.contains(sessionId) else { return }
        waiting.remove(sessionId)
        Notify.clear(sessionId: sessionId)
    }

    /// A notification was clicked: bring the window forward on that session.
    /// `tries` > 0 waits for the session list (a link can start the app) and says so if it never shows up.
    func open(sessionId: String, tries: Int = 0) {
        NSApp.activate(ignoringOtherApps: true)
        if let session = sessions.first(where: { $0.id == sessionId }) { return open(session) }
        guard tries > 0 else { return }
        if tries == 1 { message = "No session \(sessionId.prefix(8)) found."; return }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.open(sessionId: sessionId, tries: tries - 1) }
    }

    enum LinkAction: Equatable {
        case open(String)                                   // session id
        case start(prompt: String, cwd: String?, title: String?)
    }

    /// claudedesk://open/<full session id> (a short id could match two sessions), or
    /// claudedesk://new?prompt=…[&cwd=/abs/folder][&title=…].
    nonisolated static func linkAction(_ link: String) -> LinkAction? {
        guard let url = URL(string: link), url.scheme == "claudedesk",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let query = { (name: String) in parts.queryItems?.first { $0.name == name }?.value }
        switch url.host {
        case "open":
            let id = url.lastPathComponent.lowercased()
            return UUID(uuidString: id) == nil ? nil : .open(id)
        case "new":
            guard let prompt = query("prompt")?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else { return nil }
            return .start(prompt: prompt, cwd: query("cwd").flatMap { $0.hasPrefix("/") ? $0 : nil }, title: query("title"))
        default:
            return nil
        }
    }

    func handle(link: String) {
        switch Self.linkAction(link) {
        case .open(let id): open(sessionId: id, tries: 10)
        case .start(let prompt, let cwd, let title): startFromLink(prompt: prompt, cwd: cwd, title: title)
        case nil: break
        }
    }

    /// Any web page can fire a link, so a new session starts only after you read its prompt and say yes.
    private func startFromLink(prompt: String, cwd: String?, title: String?) {
        NSApp.activate(ignoringOtherApps: true)
        let folder = cwd ?? Pref.newSessionFolder
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else {
            message = "No folder \(folder)."
            return
        }
        let alert = NSAlert()
        alert.messageText = "Start a session from a link?"
        alert.informativeText = "In \((folder as NSString).abbreviatingWithTildeInPath), with this prompt:"
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        text.string = prompt
        text.isEditable = false
        text.font = .systemFont(ofSize: 12)
        let scroll = NSScrollView(frame: text.frame)
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Cancel")            // first button: Return cancels
        alert.addButton(withTitle: "Start").keyEquivalent = ""
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        startAndAttach(resuming: nil, prompt: prompt, title: title ?? "New session", cwd: folder)
    }

    /// The latest rename wins, whether made here or with /rename; then Claude's own title. An untitled
    /// fork shows "fork of <parent>" until it gets one.
    func title(_ session: SessionInfo) -> String {
        let meta = state.meta(session.id)
        // A name set here wins unless a /rename in the session came after it.
        if let name = meta.name, session.renamedAt.map({ (meta.renamedAt ?? .distantPast) > $0 }) ?? true {
            return name
        }
        if let parent = meta.parent, ["New session", "Untitled"].contains(session.title) {
            return "fork of " + (sessions.first { $0.id == parent }.map(title) ?? "a session")
        }
        return session.title
    }

    /// Sessions that are not forks of another listed session, for a group.
    func roots(_ list: [SessionInfo]) -> [SessionInfo] {
        let ids = Set(sessions.map(\.id))
        return list.filter { state.meta($0.id).parent.map { !ids.contains($0) } ?? true }
    }

    func forks(of id: String) -> [SessionInfo] {
        sessions.filter { state.meta($0.id).parent == id }
    }

    /// One pinned row: a project, or a session with the forks under it.
    enum Pin: Hashable {
        case project(String)
        case session(String)
        var key: String {
            switch self {
            case .project(let name): return "project:" + name
            case .session(let id): return "session:" + id
            }
        }
    }

    /// Pinned projects and sessions as one list, in the order they were pinned (or dragged to).
    /// Pins made before the order was kept go at the end.
    var pins: [Pin] {
        let projects = state.projects.filter(\.value.pinned).keys.sorted().map(Pin.project)
        let listed = Set(sessions.map(\.id))
        let pinnedSessions = sessions.filter { state.meta($0.id).pinned }.map { Pin.session($0.id) }
        let all = projects + pinnedSessions
        let byKey = Dictionary(all.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let order = state.pinOrder ?? []
        let ordered = order.compactMap { byKey[$0] }
        return ordered + all.filter { !order.contains($0.key) }.filter {
            if case .session(let id) = $0 { return listed.contains(id) }
            return true
        }
    }

    /// The sessions a pinned session row shows: itself and its forks, unless a fork has its own pin.
    func pinnedGroup(_ id: String) -> [SessionInfo] {
        sessions.filter { $0.id == id || (!state.meta($0.id).pinned && root(of: $0.id) == id) }
    }

    func movePin(_ key: String, to target: String) {
        var order = pins.map(\.key)
        guard let from = order.firstIndex(of: key), let to = order.firstIndex(of: target), from != to else { return }
        order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        state.pinOrder = order
        state.save()
    }

    private func setPinned(_ key: String, _ pinned: Bool) {
        var order = (state.pinOrder ?? pins.map(\.key)).filter { $0 != key }
        if pinned { order.append(key) }   // a new pin goes at the bottom
        state.pinOrder = order
    }

    var otherProjects: [String] { state.projects.filter { !$0.value.pinned }.keys.sorted() }

    func sessions(inProject name: String) -> [SessionInfo] {
        sessions.filter { state.project(of: $0.id) == name && !state.meta($0.id).pinned && !isArchived($0) && !isAutomated($0.id) }
    }

    // MARK: - archive

    func isArchived(_ session: SessionInfo) -> Bool { state.meta(session.id).archived == true }
    /// Archived sessions, newest first, for the "Archived (N)" list.
    var archivedSessions: [SessionInfo] { sessions.filter(isArchived) }
    /// The sidebar shows one of these lists in place of the usual sections (picked in its footer).
    enum SideList { case background, archived }
    @Published var sideList: SideList?

    func setArchived(_ session: SessionInfo, _ archived: Bool) {
        update(session.id) { $0.archived = archived ? true : nil }
        objectWillChange.send()
    }

    /// Recents with no message for 30 days: the "Archive older than 30 days" action takes these.
    var staleRecents: [SessionInfo] {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        return looseSessions.filter { $0.modified < cutoff }
    }

    /// Background list: deletes the runs that did nothing, after asking.
    func clearIdleRuns() {
        let doomed = automatedSessions.filter { idleRuns.contains($0.id) }
        guard !doomed.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Delete \(doomed.count) background session\(doomed.count == 1 ? "" : "s") that did nothing?"
        alert.informativeText = "They stopped without running a single tool (test messages and the like):\n"
            + doomed.prefix(10).map { "• " + title($0) }.joined(separator: "\n")
            + (doomed.count > 10 ? "\n…and \(doomed.count - 10) more" : "")
            + "\n\nTheir conversations are deleted and can't be resumed."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let ids = Set(doomed.map(\.id))
        remove(doomed)
        idleRuns.subtract(ids)
        Task.detached { Claude.dropFromAutomatedList(ids) }
    }

    func archiveStale() {
        let stale = staleRecents
        let alert = NSAlert()
        alert.messageText = "Archive \(stale.count) session\(stale.count == 1 ? "" : "s") with no message for 30 days?"
        alert.informativeText = "They leave Recents. Search and ⌘P still find them, and opening one brings it back. Nothing is deleted."
        alert.addButton(withTitle: "Archive")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for session in stale { state.sessions[session.id, default: SessionMeta()].archived = true }
        state.save()
        objectWillChange.send()
    }

    /// The topmost listed ancestor. A session and its forks are one family and sit together:
    /// if any of them runs, the whole family shows under Live.
    /// Worked out once per change to the session list or fork links; the sidebar asks for every row
    /// on every redraw (rebuilding it each time made switching tabs take ~180 ms).
    func root(of id: String) -> String {
        if roots == nil {
            let ids = Set(sessions.map(\.id))
            var map: [String: String] = [:]
            for session in sessions {
                var current = session.id, steps = 0
                while let parent = state.meta(current).parent, ids.contains(parent), steps < 50 {
                    current = parent
                    steps += 1
                }
                map[session.id] = current
            }
            roots = map
        }
        return roots?[id] ?? id
    }
    private var roots: [String: String]?

    private func isPinned(_ session: SessionInfo) -> Bool {
        state.meta(session.id).pinned || state.meta(root(of: session.id)).pinned
    }

    private var liveRoots: Set<String> {
        Set(sessions.filter { running[$0.id] != nil }.map { root(of: $0.id) })
    }

    /// Families with a running member, except pinned ones (they sit just above, under Pinned).
    /// Newest started first, and only that: activity doesn't reorder them, so rows stay put while sessions work.
    var liveSessions: [SessionInfo] {
        let live = liveRoots
        return sessions.filter { live.contains(root(of: $0.id)) && !isPinned($0) && !isAutomated($0.id) }
            .sorted { ($0.started, $0.id) > ($1.started, $1.id) }
    }

    /// Recents: families with nothing running, outside projects and pins, newest first.
    var looseSessions: [SessionInfo] {
        let live = liveRoots
        return sessions.filter {
            !live.contains(root(of: $0.id)) && state.project(of: $0.id) == nil && !isPinned($0) && !isArchived($0)
                && !isAutomated($0.id)
        }
    }

    // MARK: - background sessions

    /// Sessions a script started for its own page (review agent): listed by their start script in
    /// ~/.claude/claude-desk-background.txt. They sit under "Background sessions" and never notify,
    /// until you open one: then it is an ordinary session (Live, notifications) while its tab is open.
    @Published var automatedIds: Set<String> = []
    @Published var lastReplies: [String: String] = [:]
    /// Background sessions that stopped without doing anything (no tool call): offered for deleting.
    @Published var idleRuns: Set<String> = []

    /// "running" or "stopped 14:45", then Claude's last reply.
    func backgroundNote(_ session: SessionInfo) -> String {
        let when = running[session.id] != nil ? "running"
            : "stopped " + session.modified.formatted(Calendar.current.isDateInToday(session.modified)
                ? .dateTime.hour().minute() : .dateTime.day().month().hour().minute())
        return [when, lastReplies[session.id]].compactMap { $0 }.joined(separator: " · ")
    }

    func isAutomated(_ id: String) -> Bool {
        automatedIds.contains(id) && !tabs.contains { $0.sessionId == id }
    }

    /// Background sessions it already asked to stop, so a slow stop isn't asked for twice.
    private var stoppingIdle: Set<String> = []

    /// A Background session that never ended itself (a review that broke part-way, or one from before the
    /// review learned to stop) is stopped after an hour with nothing happening. Its tab-less, so nobody is
    /// reading it, and its conversation stays: opening it resumes it.
    private func stopIdleBackground(_ activity: [String: Date]) {
        for (id, live) in running where isAutomated(id) && !stoppingIdle.contains(id) {
            guard Self.idleLongEnough(status: live.status, lastMessage: activity[id], now: Date()), let short = live.id else { continue }
            stoppingIdle.insert(id)
            Task.detached { Claude.shell("claude stop \(short)") }
        }
        stoppingIdle.formIntersection(running.keys)
    }

    nonisolated static func idleLongEnough(status: String?, lastMessage: Date?, now: Date) -> Bool {
        guard status == "idle", let lastMessage else { return false }
        return now.timeIntervalSince(lastMessage) >= 3600
    }

    /// Running ones first, then newest.
    var automatedSessions: [SessionInfo] {
        sessions.filter { isAutomated($0.id) }
            .sorted { a, b in
                let liveA = running[a.id] != nil, liveB = running[b.id] != nil
                return liveA != liveB ? liveA : a.modified > b.modified
            }
    }

    func toggleCollapsed(_ session: SessionInfo) {
        update(session.id) { $0.collapsed = $0.collapsed == true ? nil : true }
    }
    @Published var recentLimit = 10

    /// Recents as shown: the limit counts families, so a fork never gets cut off from its parent.
    var shownRecents: (sessions: [SessionInfo], hidden: Int) {
        let recents = looseSessions
        let roots = recents.filter { root(of: $0.id) == $0.id }
        let shown = Set(roots.prefix(recentLimit).map(\.id))
        return (recents.filter { shown.contains(root(of: $0.id)) }, max(roots.count - recentLimit, 0))
    }

    /// A group's rows in the order the sidebar draws them: forks under their parent unless folded.
    func treeOrder(_ group: [SessionInfo]) -> [SessionInfo] {
        let ids = Set(group.map(\.id))
        func walk(_ session: SessionInfo) -> [SessionInfo] {
            let forks = state.meta(session.id).collapsed == true ? [] : group.filter { state.meta($0.id).parent == session.id }
            return [session] + forks.flatMap(walk)
        }
        return group.filter { state.meta($0.id).parent.map { !ids.contains($0) } ?? true }.flatMap(walk)
    }

    /// Every session row on screen, top to bottom: pins, Live, open projects, Recents.
    var sidebarOrder: [SessionInfo] {
        switch sideList {
        case .background: return automatedSessions
        case .archived: return archivedSessions
        case nil: break
        }
        let pinned = pins.flatMap { pin -> [SessionInfo] in
            switch pin {
            case .session(let id): return treeOrder(pinnedGroup(id))
            case .project(let name): return state.projects[name]?.open == true ? treeOrder(sessions(inProject: name)) : []
            }
        }
        let projects = otherProjects.filter { state.projects[$0]?.open == true }.flatMap { treeOrder(sessions(inProject: $0)) }
        // A live session also sits under its project: it gets one stop, at its first place.
        var seen = Set<String>()
        return (pinned + treeOrder(liveSessions) + projects + treeOrder(shownRecents.sessions)).filter { seen.insert($0.id).inserted }
    }

    /// Every session whose name, title, folder or id contains the search words.
    /// The old name that matched the search, when the current one didn't.
    func matchedPastTitle(_ session: SessionInfo) -> String? {
        let words = search.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty, !words.allSatisfy({ title(session).lowercased().contains($0) }) else { return nil }
        return (pastTitles[session.id] ?? []).first { past in words.allSatisfy { past.lowercased().contains($0) } }
    }

    var searchResults: [SessionInfo] { sessions(matching: search) }

    /// Sessions where every word is found, best match first; ties keep the newest-first order.
    func sessions(matching query: String) -> [SessionInfo] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return sessions.compactMap { session in matchLevel(session, words).map { (session, $0) } }
            .enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    func matchLevel(_ session: SessionInfo, _ words: [String]) -> Int? {
        Self.matchLevel(words, in: [[title(session), state.project(of: session.id) ?? ""],
                                    [session.title] + (pastTitles[session.id] ?? []),
                                    [session.cwd, session.id]])
    }

    /// 0 when every word is in the title or project, 1 when some word is only in an older title,
    /// 2 when some word is only in the folder or id; nil when a word is nowhere. A plain "contains"
    /// over everything let "dev" or "desk" match every session through its folder.
    nonisolated static func matchLevel(_ words: [String], in levels: [[String]]) -> Int? {
        let texts = levels.map { $0.joined(separator: " ").lowercased() }
        var worst = 0
        for word in words {
            guard let level = texts.firstIndex(where: { $0.contains(word) }) else { return nil }
            worst = max(worst, level)
        }
        return worst
    }

    // MARK: - tabs

    func switchTab(by step: Int) {
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == selectedTabId } ?? 0
        select(tabs[(current + step + tabs.count) % tabs.count])
    }

    func select(_ tab: SessionTab) {
        listPick = nil
        if let split, ![split.left, split.right].contains(tab.id) { self.split = nil }   // picked a tab outside it
        seen(tab.sessionId)
        selectedTabId = tab.id
        // The new tab's details straight away, on their own: the full refresh waits on `claude agents`
        // and is skipped when one is already running, which left the panel blank for up to 4 s.
        let file = sessions.first { $0.id == tab.sessionId }?.file
        let cwd = tab.cwd, id = tab.id
        if file == nil { details = nil }
        Task.detached {
            let details = file.map(Claude.details(of:))
            let branch = Claude.shell("git branch --show-current 2>/dev/null", in: cwd)
            await MainActor.run {
                guard self.selectedTabId == id else { return }   // switched again meanwhile
                self.details = details
                self.branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        refresh()
    }

    /// Open a saved session: switch to its tab, else attach to it, starting it in the background first if needed.
    func open(_ session: SessionInfo) {
        if isArchived(session) { setArchived(session, false) }   // opening one brings it back
        if let tab = tabs.first(where: { $0.sessionId == session.id }) { return select(tab) }
        if let live = running[session.id], live.kind == "interactive" {
            message = "“\(title(session))” is open in another terminal (pid \(live.pid ?? 0)). Close it there first."
            return
        }
        if let short = running[session.id]?.id {
            return addTab(sessionId: session.id, shortId: short, title: title(session), cwd: session.cwd)
        }
        startAndAttach(resuming: session.id, title: title(session), cwd: session.cwd)
    }

    func newSession(inProject project: String? = nil) {
        let cwd = project.flatMap { state.projects[$0]?.cwd } ?? Pref.newSessionFolder
        startAndAttach(resuming: nil, title: "New session", cwd: cwd) { id in
            if let project { self.update(id) { $0.project = project } }
        }
    }

    func fork(_ session: SessionInfo) {
        startAndAttach(resuming: session.id, fork: true, title: "fork of \(title(session))", cwd: session.cwd) { id in
            self.update(id) { $0.parent = session.id }
        }
    }

    func close(_ tab: SessionTab) {
        if tab.ended { return removeTab(tab) }   // its process is gone: no onExit will come
        tab.close()                               // onExit removes it
    }

    /// The tab's ×: ask whether to keep the session running or stop it, unless a choice was saved.
    func closeAsking(_ tab: SessionTab) {
        let saved = UserDefaults.standard.string(forKey: Pref.closeTab).flatMap { $0 == "ask" ? nil : $0 }
        let stopIt: Bool
        if tab.ended {
            stopIt = false   // nothing left to stop
        } else if let saved {
            stopIt = saved == "stop"
        } else {
            let alert = NSAlert()
            alert.messageText = "Close “\(tab.title)”?"
            alert.informativeText = "The session can keep running in the background (reopen it from the sidebar), or stop. Its conversation is saved either way. Reload draws the tab afresh (if part of it went missing) and keeps it open."
            // 1 keeps it running, 2 stops it, 3 reloads the tab, Escape cancels.
            alert.addButton(withTitle: "Keep running (1)").keyEquivalent = "1"
            alert.addButton(withTitle: "Stop session (2)").keyEquivalent = "2"
            alert.addButton(withTitle: "Reload (3)").keyEquivalent = "3"
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Do the same next time (close only)"
            let answer = alert.runModal()
            if answer == .alertThirdButtonReturn { return reload(tab) }
            if answer.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1 { return }
            stopIt = answer == .alertSecondButtonReturn
            if alert.suppressionButton?.state == .on {
                UserDefaults.standard.set(stopIt ? "stop" : "keep", forKey: Pref.closeTab)
            }
        }
        if stopIt, let session = sessions.first(where: { $0.id == tab.sessionId }) {
            stop(session)
        } else {
            close(tab)
        }
    }

    /// Attach the tab afresh, in the same place: Claude redraws its whole screen (a missing input box comes
    /// back). The session itself keeps running untouched.
    func reload(_ tab: SessionTab) {
        guard !tab.ended, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let pair = split, shell = tab.showShell
        addTab(sessionId: tab.sessionId, shortId: tab.shortId, title: tab.title, cwd: tab.cwd, at: index)
        let fresh = tabs[index]
        if let pair {   // keep a split it was part of
            split = SplitPair(left: pair.left == tab.id ? fresh.id : pair.left, right: pair.right == tab.id ? fresh.id : pair.right)
        }
        if shell { fresh.toggleShell() }
        close(tab)
    }

    /// Ends a background session (its conversation stays saved and can be reopened). Its tab closes with it.
    func stop(_ session: SessionInfo) {
        guard let short = running[session.id]?.id else { return }
        tabs.filter { $0.sessionId == session.id }.forEach(close)
        Task.detached {
            Claude.shell("claude stop \(short)")
            await MainActor.run { self.refresh() }
        }
    }

    /// Stop a session still on an old Claude version and resume it on the installed one, in the same
    /// tab position. The conversation is kept; only the process is new.
    /// `then` runs once it is back, to chain several restarts one after another.
    func restartOnNewVersion(_ session: SessionInfo, select: Bool = true, then next: (() -> Void)? = nil) {
        guard let short = running[session.id]?.id else { next?(); return }
        let pid = running[session.id]?.pid
        let index = tabs.firstIndex { $0.sessionId == session.id }
        tabs.filter { $0.sessionId == session.id }.forEach(close)
        message = "Restarting on the new version…"
        Task.detached {
            Claude.shell("claude stop \(short)")
            // `claude stop` returns about a second before the process exits (and `claude agents` drops it
            // at once). Resuming while it still lives starts a new, empty session, so wait for the process.
            if let pid {
                for _ in 0..<100 where kill(Int32(pid), 0) == 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
            }
            guard let index else {
                // No tab open for it: bring it back in the background only.
                _ = Claude.startBackground(resuming: session.id, in: session.cwd)
                await MainActor.run { self.message = nil; self.refresh(); next?() }
                return
            }
            await MainActor.run {
                self.startAndAttach(resuming: session.id, title: self.title(session), cwd: session.cwd, at: index,
                                    select: select, then: { _ in DispatchQueue.main.async { next?() } })
            }
        }
    }

    /// Setting on (default): a session on an old Claude version restarts on the new one by itself once it
    /// has been quiet for 10 minutes (no message), one at a time, without taking the selected tab.
    private var autoRestarting = false
    private func restartQuietOnNewVersion() {
        guard Pref.restartOnNewClaude, !autoRestarting else { return }
        var queue = restartable.filter { Self.quietLongEnough(lastWrite: $0.modified, now: Date()) }
        guard !queue.isEmpty else { return }
        autoRestarting = true
        func next() {
            guard !queue.isEmpty else { autoRestarting = false; return }
            let session = queue.removeFirst()
            // Still quiet and still old? Things can change while the ones before it restart.
            guard restartable.contains(where: { $0.id == session.id }) else { return next() }
            restartOnNewVersion(session, select: false, then: next)
        }
        next()
    }

    nonisolated static func quietLongEnough(lastWrite: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastWrite) >= 600
    }

    /// Sessions on an old Claude version that can restart now (not mid-turn, not asking).
    var restartable: [SessionInfo] {
        sessions.filter { oldVersions[$0.id] != nil && !isWorking($0.id) && !isAsking($0.id) }
    }

    /// Restart every idle old-version session, one at a time (each waits for its old process).
    func restartAllOnNewVersion() {
        var queue = restartable
        func next() {
            guard !queue.isEmpty else { return }
            restartOnNewVersion(queue.removeFirst(), then: next)
        }
        next()
    }

    func closeSelectedTab() { selectedTab.map(close) }

    /// A tab whose session ended: start the session again in the background and attach a fresh tab.
    func resume(_ tab: SessionTab) {
        let id = tab.sessionId
        Task.detached {
            // Asked fresh: after `claude respawn` the session runs again while the tab still shows it ended.
            let live = Self.liveBackgroundId(of: id, in: Claude.running())
            await MainActor.run {
                let index = self.tabs.firstIndex { $0.id == tab.id }
                self.tabs.removeAll { $0.id == tab.id }
                let title = self.sessions.first { $0.id == id }.map(self.title) ?? tab.title
                // The new tab goes back where the old one was. A session that's still running gets the tab
                // attached to it: resuming it would make Claude continue it in a copy with a new id.
                if let short = live {
                    self.addTab(sessionId: id, shortId: short, title: title, cwd: tab.cwd, at: index)
                } else {
                    self.startAndAttach(resuming: id, title: title, cwd: tab.cwd, at: index)
                }
            }
        }
    }

    /// A tab's connection ended but the session may be back on its own (`claude respawn`, the daemon restarting
    /// it): look for it for 10 seconds and attach a fresh tab in the same place, so no Resume is needed.
    private func reattachIfRunning(_ tab: SessionTab, tries: Int = 5) {
        let id = tab.sessionId
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            Task.detached {
                let live = Self.liveBackgroundId(of: id, in: Claude.running())
                await MainActor.run {
                    guard tab.ended, let index = self.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
                    guard let short = live else {
                        if tries > 1 { self.reattachIfRunning(tab, tries: tries - 1) }
                        return
                    }
                    let wasSelected = self.selectedTabId == tab.id
                    self.tabs.remove(at: index)
                    self.addTab(sessionId: id, shortId: short, title: tab.title, cwd: tab.cwd, at: index, select: wasSelected)
                }
            }
        }
    }

    /// The short id of the session's running background copy, if Claude still runs it.
    nonisolated static func liveBackgroundId(of sessionId: String, in running: [RunningSession]) -> String? {
        running.first { $0.sessionId == sessionId && $0.kind == "background" && $0.state != "stopped" }?.id
    }

    /// Removes a session for good: stops it, drops it from Claude's session list, deletes its saved
    /// conversation, and forgets Claude Desk's notes on it. Asks first.
    /// Forks of a session at any depth (forks of forks too).
    private func allForks(of id: String) -> [SessionInfo] {
        let children = forks(of: id)
        return children + children.flatMap { allForks(of: $0.id) }
    }

    /// Asks first. With forks, offers to delete them too or keep them.
    func delete(_ session: SessionInfo) {
        let forks = allForks(of: session.id)
        let alert = NSAlert()
        alert.messageText = "Delete “\(title(session))”?"
        if forks.isEmpty {
            alert.informativeText = "Its conversation is deleted and can't be resumed."
            alert.addButton(withTitle: "Delete")
        } else {
            let count = forks.count == 1 ? "its fork" : "its \(forks.count) forks"
            alert.informativeText = "Its conversation is deleted and can't be resumed. You can delete \(count) too, or keep them."
            alert.addButton(withTitle: "Delete with \(forks.count == 1 ? "fork" : "\(forks.count) forks")")
            alert.addButton(withTitle: "Delete only this")
        }
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let choice = alert.runModal()
        if choice == .alertFirstButtonReturn {
            remove([session] + forks)
        } else if !forks.isEmpty, choice == .alertSecondButtonReturn {
            remove([session])
        }
    }

    /// Stops, removes from Claude's list, and deletes the conversations. Can't be undone.
    private func remove(_ doomed: [SessionInfo]) {
        let ids = Set(doomed.map(\.id))
        tabs.filter { ids.contains($0.sessionId) }.forEach(close)
        let jobs = doomed.map { (short: running[$0.id]?.id ?? String($0.id.prefix(8)), file: $0.file) }
        for id in ids { state.sessions[id] = nil }
        state.pinOrder?.removeAll { ids.map { Pin.session($0).key }.contains($0) }
        state.save()
        sessions.removeAll { ids.contains($0.id) }
        Task.detached {
            for job in jobs {
                Claude.shell("claude stop \(job.short) >/dev/null 2>&1; claude rm \(job.short) >/dev/null 2>&1")
                try? FileManager.default.removeItem(at: job.file)
                try? FileManager.default.removeItem(at: job.file.deletingPathExtension())   // its tool-results folder
            }
            await MainActor.run { self.refresh() }
        }
    }

    private func startAndAttach(resuming sessionId: String?, fork: Bool = false, prompt: String? = nil, title: String, cwd: String,
                                at index: Int? = nil, select: Bool = true, then: ((String) -> Void)? = nil) {
        message = fork ? "Forking…" : "Starting…"
        Task.detached {
            let short = Claude.startBackground(resuming: sessionId, fork: fork, prompt: prompt, in: cwd)
            let live = Claude.running().first { $0.id == short }
            await MainActor.run {
                self.message = nil
                // A fork gets a new session id; only a plain resume may fall back to the old one.
                guard let short, let id = live?.sessionId ?? (fork ? nil : sessionId) else {
                    self.message = "Couldn't start the session."
                    return
                }
                then?(id)
                self.addTab(sessionId: id, shortId: short, title: title, cwd: cwd, at: index, select: select)
            }
        }
    }

    private func addTab(sessionId: String, shortId: String, title: String, cwd: String, at index: Int? = nil,
                        select selectIt: Bool = true) {
        let tab = SessionTab(sessionId: sessionId, shortId: shortId, title: title, cwd: cwd)
        tab.onExit = { [weak self, weak tab] in
            guard let self, let tab else { return }
            // Stopped elsewhere (Mac restart, daemon, `claude stop`): keep the tab with a Resume button.
            if !tab.closedHere {
                tab.ended = true
                tab.shell?.terminate()
                self.reattachIfRunning(tab)
                // The log line lands as the process exits: read it a moment later.
                let short = tab.shortId
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    let log = (try? String(contentsOf: Claude.daemonLog, encoding: .utf8)) ?? ""
                    let reason = Claude.stopReason(log: log, shortId: short)
                    DispatchQueue.main.async { tab.endReason = reason }
                }
                return
            }
            self.removeTab(tab)
        }
        tabs.insert(tab, at: min(index ?? tabs.count, tabs.count))
        guard selectIt else { return }
        select(tab)
        if let pending = pendingBeside, pending.sessionId == sessionId {
            pendingBeside = nil
            if tabs.contains(where: { $0.id == pending.left }) { split = SplitPair(left: pending.left, right: tab.id) }
        }
        // A new tab's terminal takes the keyboard as it is added, but SwiftUI can hand focus to the
        // sidebar search after that (⌘N landed there). Take it again once the tab is on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak tab] in
            guard let self, let tab, self.selectedTabId == tab.id, !self.quickOpen else { return }
            tab.terminal.window?.makeFirstResponder(tab.terminal)
        }
    }

    private func removeTab(_ tab: SessionTab) {
        if let split, [split.left, split.right].contains(tab.id) { self.split = nil }
        let index = tabs.firstIndex { $0.id == tab.id }
        tabs.removeAll { $0.id == tab.id }
        if selectedTabId == tab.id, let index {
            selectedTabId = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
    }

    // MARK: - pins, projects, names

    private func update(_ id: String, _ change: (inout SessionMeta) -> Void) {
        var meta = state.meta(id)
        change(&meta)
        state.sessions[id] = meta
        state.save()
    }

    func togglePin(_ session: SessionInfo) {
        let pinned = !state.meta(session.id).pinned
        setPinned(Pin.session(session.id).key, pinned)
        update(session.id) { $0.pinned = pinned }
    }

    func move(_ session: SessionInfo, to project: String?) { update(session.id) { $0.project = project } }

    /// ↑/↓ move through the sidebar search results and ⏎ opens the picked one, while the search box has the keyboard.
    private func searchKey(_ event: NSEvent) -> Bool {
        guard [125, 126, 36, 76].contains(event.keyCode),
              let editor = event.window?.firstResponder as? NSTextView,
              (editor.delegate as? NSTextField)?.placeholderString == "Search sessions" else { return false }
        // Nothing typed: ↑/↓ walk the sidebar's own rows, ⏎ opens the picked one.
        if search.isEmpty {
            let rows = sidebarOrder
            let at = listPick.flatMap { id in rows.firstIndex { $0.id == id } }
            switch event.keyCode {
            case 125: if !rows.isEmpty { listPick = rows[min((at ?? -1) + 1, rows.count - 1)].id }
            case 126: if !rows.isEmpty { listPick = rows[max((at ?? rows.count) - 1, 0)].id }
            default:
                guard let at else { return false }
                listPick = nil
                open(rows[at])
            }
            return true
        }
        let results = searchResults
        guard !results.isEmpty else { return false }
        switch event.keyCode {
        case 125: searchPick = min(searchPick + 1, results.count - 1)
        case 126: searchPick = max(searchPick - 1, 0)
        default: open(results[min(searchPick, results.count - 1)])
        }
        return true
    }

    func copyResumeCommand(_ session: SessionInfo) {
        let command = "cd \(DeskTerminalView.escaped(session.cwd)) && claude --resume \(session.id)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        message = "Copied: \(command)"
    }

    func setOpen(project name: String, _ open: Bool) {
        state.projects[name]?.open = open ? true : nil
        state.save()
    }

    /// A session dropped on a project joins it. A pinned session stays at its own pin.
    func drop(_ key: String, onProject name: String) -> Bool {
        guard key.hasPrefix("session:"), let session = sessions.first(where: { "session:" + $0.id == key }),
              !state.meta(session.id).pinned, state.project(of: session.id) != name else { return false }
        move(session, to: name)
        setOpen(project: name, true)
        return true
    }

    func rename(_ session: SessionInfo) {
        guard let name = Ask.text("Rename session", value: title(session)) else { return }
        update(session.id) { $0.name = name.isEmpty ? nil : name; $0.renamedAt = Date() }
        tabs.filter { $0.sessionId == session.id }.forEach { $0.title = title(session) }
    }

    @discardableResult
    func newProject(adding session: SessionInfo? = nil) -> String? {
        guard let name = Ask.text("New project", value: ""), !name.isEmpty,
              let folder = Ask.folder(start: session?.cwd ?? Claude.devFolder) else { return nil }
        state.projects[name] = Project(cwd: folder)
        state.save()
        if let session { move(session, to: name) }
        return name
    }

    func togglePin(project name: String) {
        let pinned = !(state.projects[name]?.pinned ?? false)
        setPinned(Pin.project(name).key, pinned)
        state.projects[name]?.pinned = pinned
        state.save()
    }

    func rename(project name: String) {
        guard let newName = Ask.text("Rename project", value: name), !newName.isEmpty, newName != name,
              let project = state.projects.removeValue(forKey: name) else { return }
        state.projects[newName] = project
        for (id, meta) in state.sessions where meta.project == name { state.sessions[id]?.project = newName }
        state.pinOrder = state.pinOrder?.map { $0 == Pin.project(name).key ? Pin.project(newName).key : $0 }
        state.save()
    }

    /// Removes the project only; its sessions go back to Recents.
    func delete(project name: String) {
        state.projects[name] = nil
        for (id, meta) in state.sessions where meta.project == name { state.sessions[id]?.project = nil }
        state.pinOrder?.removeAll { $0 == Pin.project(name).key }
        state.save()
    }
}

/// Small native prompts.
enum Ask {
    @MainActor static func text(_ title: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : nil
    }

    @MainActor static func folder(start: String) -> String? {
        let panel = NSOpenPanel()
        panel.message = "Folder new sessions in this project start in"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: start)
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
