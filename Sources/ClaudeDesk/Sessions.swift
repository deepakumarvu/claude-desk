// Reads Claude Code's own data: saved sessions (~/.claude/projects/*/*.jsonl) and running ones
// (`claude agents --json`). Starts and attaches background sessions.
import Foundation

struct SessionInfo: Identifiable, Hashable {
    let id: String          // session id (transcript file name)
    let title: String
    let cwd: String
    let modified: Date
    let file: URL
    var renamedAt: Date? = nil   // last /rename in the session (Claude saves it in custom-title.json)
    var started: Date = .distantPast   // when the session began (its transcript was created)
    var copiedFrom: String? = nil      // Claude continued this session from another one in a copy
}

/// What the right panel shows for one session.
struct SessionDetails {
    var model: String?
    var contextTokens: Int?
    var artifacts: [Artifact] = []
    var cost: Double = 0             // API-price estimate, subagents included
    var unpricedModels = false       // some tokens came from a model without a known price
    var workingSeconds: Double = 0   // time with messages coming, gaps over 5 min left out
    var cwd: String?                 // the folder of the latest message (moves when the session enters a worktree)
}

/// A page the session published to claude.ai (claude-artifacts tool).
struct Artifact: Hashable {
    let slug: String
    let title: String
    let url: String
}

struct RunningSession: Decodable {
    let id: String?          // short id, background sessions only
    let sessionId: String?
    let kind: String         // "background" | "interactive"
    let pid: Int?
    let cwd: String?
    let startedAt: Double?   // ms since 1970
    let name: String?
    let status: String?      // "busy" | "idle"
    let state: String?       // "blocked" | "done" ...
}

enum Claude {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let projects = home.appendingPathComponent(".claude/projects")
    static let devFolder = home.appendingPathComponent("Desktop/dev").path

    /// Whether the session's last turn has ended. Claude reports a session as busy while a background
    /// job it started is still running (a watch loop, a server), even after its turn is over.
    static func turnEnded(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 65_536 ? size - 65_536 : 0)
        let tail = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in tail.split(separator: "\n").reversed() {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = record["type"] as? String else { continue }
            // Escape writes "[Request interrupted by user]" as a user record: that ends the turn too.
            if type == "user", Self.isInterruptMarker(record) { return true }
            if type == "user" || type == "assistant" { return false }
            if type == "system", let sub = record["subtype"] as? String,
               sub == "turn_duration" || sub == "stop_hook_summary" { return true }
        }
        return false
    }

    /// The first line of Claude's last written reply (read from the transcript's end), markdown marks dropped.
    /// Reads the last 256 KB first; when that holds only tool calls (a session resumed for a quick step),
    /// the whole file.
    /// "<repo>/.claude/worktrees/TPD-1-x/sub" → "TPD-1-x"; nil when the folder is not in a worktree.
    nonisolated static func worktreeName(_ cwd: String) -> String? {
        guard let range = cwd.range(of: "/.claude/worktrees/") else { return nil }
        return cwd[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    /// The session's context use as Claude reports it: the status line script writes
    /// `context_window.used_percentage` to ~/.claude/context-percent/<session id>.
    static func savedContextPercent(_ sessionId: String) -> Int? {
        let file = home.appendingPathComponent(".claude/context-percent/\(sessionId)")
        return (try? String(contentsOf: file, encoding: .utf8))
            .flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { Int($0.rounded()) }
    }

    /// The folder's name when a session works outside the folder its tab started in
    /// ("~/dev" → "~/dev/helm-charts" gives "helm-charts"; a deeper folder gives its top folder under the start).
    nonisolated static func movedFolder(_ cwd: String, from start: String) -> String? {
        let a = (cwd as NSString).standardizingPath, b = (start as NSString).standardizingPath
        guard a != b else { return nil }
        if a.hasPrefix(b + "/") { return a.dropFirst(b.count + 1).split(separator: "/").first.map(String.init) }
        return (a as NSString).lastPathComponent
    }

    static func lastReply(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        for start in size > 262_144 ? [size - 262_144, 0] : [0] {
            try? handle.seek(toOffset: start)
            let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
            let records = text.split(separator: "\n").reversed().compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            if let reply = firstLineOfLastReply(records) { return reply }
        }
        return nil
    }

    /// `records` newest first.
    nonisolated static func firstLineOfLastReply(_ records: [[String: Any]]) -> String? {
        for record in records where record["type"] as? String == "assistant" {
            let blocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            let line = text.split(separator: "\n").lazy
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*-> \t")).replacingOccurrences(of: "**", with: "") }
                .first { !$0.isEmpty }
            if let line { return line }
        }
        return nil
    }

    static func isInterruptMarker(_ record: [String: Any]) -> Bool {
        let content = (record["message"] as? [String: Any])?["content"]
        let text = (content as? String) ?? ((content as? [[String: Any]])?.first?["text"] as? String) ?? ""
        return text.hasPrefix("[Request interrupted by user")
    }

    /// Runs a command in a login shell, so PATH matches a terminal tab. Returns stdout.
    @discardableResult
    static func shell(_ command: String, in directory: String? = nil) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        do { try process.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    static func running() -> [RunningSession] {
        let output = shell("claude agents --json")
        guard let start = output.firstIndex(of: "[") else { return [] }
        return (try? JSONDecoder().decode([RunningSession].self, from: Data(output[start...].utf8))) ?? []
    }

    /// Starts a background session (new, resuming `sessionId`, or forking it) and returns its short id.
    /// The Claude binary a process runs (a versioned file, e.g. …/claude/versions/2.1.339).
    static func binary(of pid: Int) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// Memory a process and everything it started (tools, MCP servers) use, as Activity Monitor
    /// counts it (footprint: compressed memory included).
    static func memory(of pid: Int) -> UInt64 {
        var usage = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(Int32(pid), RUSAGE_INFO_V4, $0) == 0 }
        }
        let own = ok ? usage.ri_phys_footprint : 0
        var children = [Int32](repeating: 0, count: 256)
        let count = Int(proc_listchildpids(Int32(pid), &children, Int32(children.count * MemoryLayout<Int32>.size)))
        return own + children.prefix(max(count, 0)).reduce(0) { $0 + memory(of: Int($1)) }
    }

    /// The binary `claude` points at now: after an update, the new version.
    static func installedBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    }

    /// The version a running session is stuck on when a newer one is installed, else nil.
    /// Only versioned installs (…/versions/<v>) are compared, so other setups never get a false mark.
    nonisolated static func oldVersion(running: String, installed: String) -> String? {
        guard let a = version(of: running), let b = version(of: installed), a != b else { return nil }
        return a
    }

    /// "…/versions/2.1.346" → "2.1.346"; since 2.1.347 a version is an app bundle:
    /// "…/versions/bundles/2.1.348@bfb4dc495c2b.6dbed320/claude.app/Contents/MacOS/claude" → "2.1.348".
    nonisolated static func version(of binary: String) -> String? {
        let parts = binary.split(separator: "/").map(String.init)
        guard let i = parts.lastIndex(of: "versions"), i + 1 < parts.count else { return nil }
        if parts[i + 1] == "bundles" {
            return i + 2 < parts.count ? parts[i + 2].split(separator: "@").first.map(String.init) : nil
        }
        return i + 2 == parts.count ? parts[i + 1] : nil
    }

    /// Why a background session last stopped, from `~/.claude/daemon.log`:
    ///   "bg retire <id>: settled, idle 4h [low memory]" then "bg settled <id> (done)": stopped to free memory
    ///   "bg retire <id>: settled, idle 12h" then "(done)": stopped after a long idle
    ///   "bg settled <id> (killed)" with no retire: `claude stop` (from a terminal or another app)
    /// nil when the log doesn't say (a Mac restart writes nothing).
    nonisolated static func stopReason(log: String, shortId: String) -> String? {
        var retire: String?, reason: String?
        for line in log.split(separator: "\n") where line.contains(" \(shortId)") {
            if line.contains("bg claimed-spare \(shortId)") || line.contains("bg spawned \(shortId)") {
                retire = nil; reason = nil                       // started again: only the last stop counts
            } else if let range = line.range(of: "bg retire \(shortId): ") {
                retire = String(line[range.upperBound...])
            } else if line.contains("bg settled \(shortId) (") {
                if let retire {
                    let idle = retire.range(of: #"idle \w+"#, options: .regularExpression).map { String(retire[$0]) } ?? "idle"
                    reason = retire.contains("[low memory]")
                        ? "Claude stopped it to free memory (it was \(idle))."
                        : "Claude stopped it after it sat \(idle)."
                } else if line.contains("(killed)") {
                    reason = "It was stopped with `claude stop` (from a terminal or another app)."
                } else {
                    reason = "Its process exited."
                }
                retire = nil
            }
        }
        return reason
    }

    static var daemonLog: URL { home.appendingPathComponent(".claude/daemon.log") }

    static func startBackground(resuming sessionId: String?, fork: Bool = false, prompt: String? = nil, in directory: String) -> String? {
        var flags = sessionId.map { " --resume \($0)" } ?? ""
        if fork { flags += " --fork-session" }
        if let prompt { flags += " '" + prompt.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let output = shell("claude --bg\(flags)", in: directory)
        guard let range = output.range(of: #"backgrounded · (\w+)"#, options: .regularExpression) else {
            NSLog("claude --bg failed: %@", output)
            return nil
        }
        return String(output[range].split(separator: " ").last!)
    }

    static let automatedList = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/claude-desk-background.txt")

    /// Whether a transcript has any tool call. A background run without one did no work (a test message
    /// answered "ok"); a real review makes dozens.
    static func madeToolCalls(_ file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return true }   // unknown: keep it
        return data.range(of: Data(#""type":"tool_use""#.utf8)) != nil
    }

    /// Drops ids from the background list file.
    static func dropFromAutomatedList(_ ids: Set<String>) {
        let text = (try? String(contentsOf: automatedList, encoding: .utf8)) ?? ""
        let kept = text.split(whereSeparator: \.isNewline).filter { !ids.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }
        try? (kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")).write(to: automatedList, atomically: true, encoding: .utf8)
    }

    /// Session ids, one per line, that start scripts wrote to the background list.
    static func automatedIds() -> Set<String> {
        let text = (try? String(contentsOf: automatedList, encoding: .utf8)) ?? ""
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { UUID(uuidString: $0) != nil })
    }

    /// Every session started from a terminal, newest first (skips `-p` / SDK runs like claude-mem's).
    /// Parsed results are cached per file until the file changes.
    static func allSessions() -> [SessionInfo] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        var sessions: [SessionInfo] = []
        for folder in folders where !folder.lastPathComponent.contains("claude-mem-observer") {
            let entries = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in entries where file.pathExtension == "jsonl" {
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if let info = cachedInfo(file, modified: date) { sessions.append(info) }
            }
        }
        return sessions.sorted { $0.modified > $1.modified }
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (Date, SessionInfo?)] = [:]

    private static func cachedInfo(_ file: URL, modified: Date) -> SessionInfo? {
        cacheLock.lock()
        let hit = cache[file.path]
        cacheLock.unlock()
        if let hit, hit.0 == modified { return hit.1 }
        var info: SessionInfo?
        if let head = readHead(file), head.entrypoint == "cli" {
            let title = titleFromEnd(file) ?? titles(file).current ?? "Untitled"
            info = SessionInfo(id: file.deletingPathExtension().lastPathComponent, title: title,
                               cwd: head.cwd, modified: lastMessageTime(file) ?? modified, file: file,
                               renamedAt: lastRename(file),
                               started: (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? modified,
                               copiedFrom: head.copiedFrom)
        }
        cacheLock.lock()
        cache[file.path] = (modified, info)
        cacheLock.unlock()
        return info
    }

    /// What has been read of one transcript so far. Transcripts only grow, so each check reads just the
    /// lines added since the last one (re-reading whole files of tens of MB every few seconds kept the app busy).
    private final class DetailsReader {
        var offset: UInt64 = 0
        var details = SessionDetails()
        var publishCalls = Set<String>()         // tool_use ids of artifact publishes
        var artifacts: [String: Artifact] = [:]  // by slug; the latest title wins
        var order: [String] = []
        var costById: [String: Double] = [:]  // one message spans several records with the same usage
        var unpriced = Set<String>()
        var lastTime: Date?
        var working: Double = 0

        func read(_ lines: [Data]) {
            // One line at a time, each in its own pool: parsed JSON is freed as we go instead of
            // piling up for a whole transcript.
            for line in lines { autoreleasepool {
                guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
                if let stamp = record["timestamp"] as? String, let time = Claude.isoTime(stamp) {
                    if let last = lastTime, case let gap = time.timeIntervalSince(last), gap > 0, gap <= 300 {
                        working += gap
                    }
                    if lastTime.map({ time > $0 }) ?? true { lastTime = time }
                }
                if let cwd = record["cwd"] as? String { details.cwd = cwd }
                guard let message = record["message"] as? [String: Any] else { return }
                if record["type"] as? String == "assistant", let model = message["model"] as? String,
                   model != "<synthetic>", let usage = message["usage"] as? [String: Any] {
                    let id = message["id"] as? String ?? UUID().uuidString
                    if let cost = Pricing.cost(model: model, usage: usage) { costById[id] = cost }
                    else { unpriced.insert(id) }
                }
                if record["type"] as? String == "assistant", message["model"] as? String != "<synthetic>",
                   let usage = message["usage"] as? [String: Any] {
                    details.model = message["model"] as? String
                    details.contextTokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                        .compactMap { usage[$0] as? Int }.reduce(0, +)
                }
                for item in message["content"] as? [[String: Any]] ?? [] {
                    let name = item["name"] as? String ?? ""
                    if item["type"] as? String == "tool_use", name.hasPrefix("mcp__claude-artifacts__"),
                       ["publish_version", "publish_files", "edit_version"].contains(where: name.hasSuffix),
                       let id = item["id"] as? String {
                        publishCalls.insert(id)
                    }
                    if item["type"] as? String == "tool_result", let id = item["tool_use_id"] as? String,
                       publishCalls.contains(id), let page = Claude.publishedPage(item["content"]) {
                        if artifacts[page.slug] == nil { order.append(page.slug) }
                        artifacts[page.slug] = page
                    }
                }
            } }
            details.artifacts = order.compactMap { artifacts[$0] }
            details.cost = costById.values.reduce(0, +)
            details.unpricedModels = !unpriced.isEmpty
            details.workingSeconds = working
        }
    }

    nonisolated(unsafe) private static var detailsReaders: [String: DetailsReader] = [:]

    /// Model, context, changed files and published pages, from the whole transcript (read once, then
    /// only what was added).
    static func details(of file: URL) -> SessionDetails {
        var details = read(file)
        // Subagents (the Agent tool) write their own transcripts next to the session's: add their cost.
        // Their time overlaps the session's, so it isn't added.
        let folder = file.deletingPathExtension().appendingPathComponent("subagents")
        for sub in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where sub.pathExtension == "jsonl" {
            let part = read(sub)
            details.cost += part.cost
            details.unpricedModels = details.unpricedModels || part.unpricedModels
        }
        return details
    }

    private static func read(_ file: URL) -> SessionDetails {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var reader = detailsReaders[file.path] ?? DetailsReader()
        guard let added = newLines(file, from: reader.offset) ?? {
            reader = DetailsReader()             // the file was replaced: start over
            return newLines(file, from: 0)
        }() else { return reader.details }
        reader.read(added.lines)
        reader.offset = added.end
        detailsReaders[file.path] = reader
        return reader.details
    }

    /// A publish result is JSON text with slug, title and url.
    fileprivate static func publishedPage(_ content: Any?) -> Artifact? {
        let texts: [String]
        if let text = content as? String { texts = [text] }
        else { texts = (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String } }
        for text in texts {
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let slug = json["slug"] as? String, let url = json["url"] as? String else { continue }
            return Artifact(slug: slug, title: json["title"] as? String ?? "Untitled page", url: url)
        }
        return nil
    }

    /// `<session>/custom-title.json` is {"customTitle", "by", "at"}; `at` is when /rename ran.
    private static func lastRename(_ file: URL) -> Date? {
        let url = file.deletingPathExtension().appendingPathComponent("custom-title.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let at = json["at"] as? String else { return nil }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.date(from: at)
    }

    // MARK: - transcript reading

    private static func readHead(_ file: URL) -> (cwd: String, entrypoint: String, copiedFrom: String?)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let head = records((try? handle.read(upToCount: 256_000)) ?? Data())
        guard let first = head.first(where: { $0["cwd"] is String }), let cwd = first["cwd"] as? String else { return nil }
        return (cwd, first["entrypoint"] as? String ?? "cli",
                copiedFrom(head, own: file.deletingPathExtension().lastPathComponent))
    }

    /// The session this one is a copy of. Resuming a session that is still running makes Claude
    /// continue in a copy with a new id; the copy's `derived-from` record names the original
    /// (`via: resume`). Compaction and launches from another session aren't copies.
    nonisolated static func copiedFrom(_ records: [[String: Any]], own: String) -> String? {
        for record in records where record["type"] as? String == "derived-from" {
            let sessions = record["sessions"] as? [[String: Any]] ?? []
            if let original = sessions.first(where: { $0["via"] as? String == "resume" })?["id"] as? String,
               original != own { return original }
        }
        return nil
    }

    /// Every title a transcript has had, read the same way: only lines added since the last check.
    private final class TitlesReader {
        var offset: UInt64 = 0
        var custom: String?, ai: String?
        var all: [String] = []              // oldest first; the current one is last
        var current: String? { custom ?? ai }  // a custom title (/rename) wins over AI titles
    }

    nonisolated(unsafe) private static var titlesReaders: [String: TitlesReader] = [:]

    private static func titles(_ file: URL) -> TitlesReader {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        var reader = titlesReaders[file.path] ?? TitlesReader()
        guard let added = newText(file, from: reader.offset) ?? {
            reader = TitlesReader()
            return newText(file, from: 0)
        }() else { return reader }
        // Jump from one title marker to the next instead of splitting the whole file into lines:
        // titles are a handful of lines in files of tens of MB.
        let marker = Data("-title\"".utf8), newline = UInt8(ascii: "\n")
        var lines: [Data] = []
        var from = added.text.startIndex
        while let hit = added.text.range(of: marker, in: from..<added.text.endIndex) {
            let start = added.text[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? added.text.startIndex
            let end = added.text[hit.upperBound...].firstIndex(of: newline) ?? added.text.endIndex
            lines.append(added.text[start..<end])
            from = end
        }
        for line in lines {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let title: String?
            switch record["type"] as? String {
            case "custom-title": title = record["customTitle"] as? String; reader.custom = title ?? reader.custom
            case "ai-title": title = record["aiTitle"] as? String; reader.ai = title ?? reader.ai
            default: title = nil
            }
            if let title, reader.all.last != title { reader.all.append(title) }
        }
        reader.offset = added.end
        titlesReaders[file.path] = reader
        return reader
    }

    /// Names Claude gave the session before its current one (it renames when the topic changes).
    static func pastTitles(_ session: SessionInfo) -> [String] {
        let reader = titles(session.file)
        return Array(Set(reader.all.filter { $0 != reader.current }))
    }

    /// Complete lines added to a file since `offset`, and the offset after the last of them.
    /// nil when the file is now shorter than `offset` (it was replaced).
    private static func newLines(_ file: URL, from offset: UInt64) -> (lines: [Data], end: UInt64)? {
        newText(file, from: offset).map { ($0.text.split(separator: UInt8(ascii: "\n")), $0.end) }
    }

    /// The same, as one slice of the mapped file.
    private static func newText(_ file: URL, from offset: UInt64) -> (text: Data, end: UInt64)? {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
        if size < offset { return nil }
        if size == offset { return (Data(), offset) }
        // Mapped, not loaded: the first read of a big transcript must not pull it all into memory.
        // The lines are slices of the mapping, not copies.
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return (Data(), offset) }
        let added = data[(data.startIndex + Int(offset))...]
        // A line still being written has no newline yet: leave it for the next check.
        guard let last = added.lastIndex(of: UInt8(ascii: "\n")) else { return (Data(), offset) }
        let complete = added[added.startIndex...last]
        return (complete, offset + UInt64(complete.count))
    }

    /// Current title from the last 512 KB, when it has one (custom title wins over AI title).
    private static func titleFromEnd(_ file: URL) -> String? {
        var custom: String?, ai: String?
        for record in records(tail(file, bytes: 512_000)) {
            switch record["type"] as? String {
            case "custom-title": custom = record["customTitle"] as? String ?? custom
            case "ai-title": ai = record["aiTitle"] as? String ?? ai
            default: break
            }
        }
        return custom ?? ai
    }

    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// A transcript timestamp ("2026-12-08T07:31:56.123Z").
    static func isoTime(_ stamp: String) -> Date? { isoFormatter.date(from: stamp) }

    /// Time of the last record that has one (messages). Closing or stopping a session appends
    /// bookkeeping records without a time, which move the file date but aren't activity.
    private static func lastMessageTime(_ file: URL) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for record in records(tail(file, bytes: 512_000)).reversed() {
            if let stamp = record["timestamp"] as? String, let date = formatter.date(from: stamp) { return date }
        }
        return nil
    }

    private static func tail(_ file: URL, bytes: UInt64) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        return (try? handle.readToEnd()) ?? Data()
    }

    private static func records(_ data: Data) -> [[String: Any]] {
        data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
    }
}
