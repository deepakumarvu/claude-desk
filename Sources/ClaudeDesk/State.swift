// What Claude Desk adds on top of Claude Code's sessions: named projects, pins, fork links and
// custom names. Saved in ~/.claude/claude-desk-state.json.
import AppKit

struct Project: Codable, Hashable {
    var cwd: String
    var pinned = false
    var open: Bool?          // unfolded in the sidebar; folded when missing
}

struct SessionMeta: Codable, Hashable {
    var project: String?
    var pinned = false
    var parent: String?      // session id this one was forked from
    var name: String?        // custom name, wins over Claude's title
    var collapsed: Bool?     // forks hidden under this session in the sidebar
    var renamedAt: Date?     // when `name` was set; the latest rename (here or /rename) wins
    var archived: Bool?      // hidden from Recents and projects; search and ⌘P still find it
}

/// The window as you left it, restored on launch.
struct Workspace: Codable {
    var openTabs: [String] = []      // session ids, in tab order
    var selected: String?
    var rightWidth: Double = 340
    var shellHeight: Double = 380
    var showRightColumn = true
    var showSidebar: Bool?           // missing = shown (older files don't have it)
    var sidebarWidth: Double?        // missing = 250
    var shellTabs: [String]?         // session ids whose side terminal was open
    var split: [String]?             // split view: left and right session ids
    var splitWidth: Double?          // split view: the left pane's width
}

struct DeskState: Codable {
    var projects: [String: Project] = [:]
    var sessions: [String: SessionMeta] = [:]
    var workspace: Workspace?
    /// Pinned projects ("project:<name>") and sessions ("session:<id>") in the order they show.
    var pinOrder: [String]? = nil

    /// CLAUDE_DESK_STATE points a test run at its own file, so it can't change the real one.
    static let file = ProcessInfo.processInfo.environment["CLAUDE_DESK_STATE"].map(URL.init(fileURLWithPath:))
        ?? Claude.home.appendingPathComponent(".claude/claude-desk-state.json")

    /// Set when the file was there but couldn't be read; the app shows it once.
    nonisolated(unsafe) static var loadProblem: String?

    /// A file that exists but can't be read is moved aside, not overwritten by the next save,
    /// so projects and pins can still be recovered from it.
    static func load(from url: URL = file) -> DeskState {
        guard FileManager.default.fileExists(atPath: url.path) else { return DeskState() }
        if let data = try? Data(contentsOf: url), let state = try? JSONDecoder().decode(DeskState.self, from: data) {
            return state
        }
        let stampFormat = DateFormatter()
        stampFormat.dateFormat = "yyyyMMdd-HHmmss"   // local time
        let stamp = stampFormat.string(from: Date())
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".broken-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        loadProblem = "Couldn't read the saved projects and pins. The file was kept as \(aside.lastPathComponent)."
        NSLog("%@", loadProblem!)
        return DeskState()
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: DeskState.file, options: .atomic)
    }

    func meta(_ id: String) -> SessionMeta { sessions[id] ?? SessionMeta() }

    /// One copy of the app at a time: two would each save their own copy of this file over the other's.
    /// The lock sits next to the state file and is let go when the process ends, crash included.
    static func claimOrQuit() {
        // O_CLOEXEC: the shells the app starts must not inherit the lock. One did (an ssh-agent started by
        // ~/.zshrc in the side terminal), kept it after the app quit, and every later launch quit at once.
        let fd = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        if fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 { return }   // kept open for the life of the process
        // Another copy holds it: bring that one forward and leave. If no copy is running, something
        // else is holding the lock by mistake: start anyway rather than never.
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSWorkspace.shared.runningApplications
            .first(where: { $0.processIdentifier != me && $0.executableURL?.lastPathComponent == "ClaudeDesk" })
        else { return }
        other.activate()
        exit(0)
    }

    /// A fork belongs to its parent's project.
    func project(of id: String) -> String? {
        var current = id, steps = 0
        while steps < 50 {
            let meta = meta(current)
            if let project = meta.project { return project }
            guard let parent = meta.parent else { return nil }
            current = parent
            steps += 1
        }
        return nil
    }
}
