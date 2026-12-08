// What Claude Desk adds on top of Claude Code's sessions: named projects, pins, fork links and
// custom names. Saved in ~/.claude/claude-desk-state.json.
import Foundation

struct Project: Codable, Hashable {
    var cwd: String
    var pinned = false
}

struct SessionMeta: Codable, Hashable {
    var project: String?
    var pinned = false
    var parent: String?      // session id this one was forked from
    var name: String?        // custom name, wins over Claude's title
    var collapsed: Bool?     // forks hidden under this session in the sidebar
    var renamedAt: Date?     // when `name` was set; the latest rename (here or /rename) wins
}

/// The window as you left it, restored on launch.
struct Workspace: Codable {
    var openTabs: [String] = []      // session ids, in tab order
    var selected: String?
    var rightWidth: Double = 340
    var shellHeight: Double = 380
    var showRightColumn = true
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

    static func load() -> DeskState {
        guard let data = try? Data(contentsOf: file) else { return DeskState() }
        return (try? JSONDecoder().decode(DeskState.self, from: data)) ?? DeskState()
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: DeskState.file, options: .atomic)
    }

    func meta(_ id: String) -> SessionMeta { sessions[id] ?? SessionMeta() }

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
