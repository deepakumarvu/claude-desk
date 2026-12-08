// Reads Claude Code's own data: saved sessions (~/.claude/projects/*/*.jsonl) and running ones
// (`claude agents --json`). Starts and attaches background sessions.
import Foundation

struct SessionInfo: Identifiable, Hashable {
    let id: String          // session id (transcript file name)
    let title: String
    let cwd: String
    let modified: Date
    let file: URL
}

/// What the right panel shows for one session.
struct SessionDetails {
    var model: String?
    var contextTokens: Int?
    var editedFiles: [String] = []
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
    static func startBackground(resuming sessionId: String?, fork: Bool = false, in directory: String) -> String? {
        var flags = sessionId.map { " --resume \($0)" } ?? ""
        if fork { flags += " --fork-session" }
        let output = shell("claude --bg\(flags)", in: directory)
        guard let range = output.range(of: #"backgrounded · (\w+)"#, options: .regularExpression) else {
            NSLog("claude --bg failed: %@", output)
            return nil
        }
        return String(output[range].split(separator: " ").last!)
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
            let title = titleFromEnd(file) ?? readTitles(file).current ?? "Untitled"
            info = SessionInfo(id: file.deletingPathExtension().lastPathComponent, title: title,
                               cwd: head.cwd, modified: lastMessageTime(file) ?? modified, file: file)
        }
        cacheLock.lock()
        cache[file.path] = (modified, info)
        cacheLock.unlock()
        return info
    }

    static func details(of file: URL) -> SessionDetails {
        var details = SessionDetails()
        var seen = Set<String>()
        for record in records(tail(file, bytes: 4_000_000)) {
            guard let message = record["message"] as? [String: Any] else { continue }
            if record["type"] as? String == "assistant", let usage = message["usage"] as? [String: Any] {
                details.model = message["model"] as? String
                details.contextTokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .compactMap { usage[$0] as? Int }.reduce(0, +)
            }
            for item in message["content"] as? [[String: Any]] ?? [] {
                guard item["type"] as? String == "tool_use",
                      ["Edit", "Write", "MultiEdit", "NotebookEdit"].contains(item["name"] as? String ?? ""),
                      let path = (item["input"] as? [String: Any])?["file_path"] as? String,
                      seen.insert(path).inserted else { continue }
                details.editedFiles.append(path)
            }
        }
        return details
    }

    // MARK: - transcript reading

    private static func readHead(_ file: URL) -> (cwd: String, entrypoint: String)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 256_000)) ?? Data()
        for record in records(data) {
            if let cwd = record["cwd"] as? String {
                return (cwd, record["entrypoint"] as? String ?? "cli")
            }
        }
        return nil
    }

    nonisolated(unsafe) private static var pastCache: [String: (Date, [String])] = [:]

    /// Names Claude gave the session before its current one (it renames when the topic changes).
    /// Reads the whole file, so it's cached until the file changes.
    static func pastTitles(_ session: SessionInfo) -> [String] {
        let modified = (try? session.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        cacheLock.lock()
        let hit = pastCache[session.file.path]
        cacheLock.unlock()
        if let hit, hit.0 == modified { return hit.1 }
        let titles = readTitles(session.file)
        let past = Array(Set(titles.all.filter { $0 != titles.current }))
        cacheLock.lock()
        pastCache[session.file.path] = (modified, past)
        cacheLock.unlock()
        return past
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

    /// Every title the session has had, oldest first; the current one is last. A custom title
    /// (/rename) wins over AI titles. Reads only the lines that hold titles.
    private static func readTitles(_ file: URL) -> (current: String?, all: [String]) {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return (nil, []) }
        let marker = Data("-title\"".utf8)
        var custom: String?, ai: String?, all: [String] = []
        for line in data.split(separator: UInt8(ascii: "\n")) where line.range(of: marker) != nil {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let title: String?
            switch record["type"] as? String {
            case "custom-title": title = record["customTitle"] as? String; custom = title ?? custom
            case "ai-title": title = record["aiTitle"] as? String; ai = title ?? ai
            default: title = nil
            }
            if let title, all.last != title { all.append(title) }
        }
        return (custom ?? ai, all)
    }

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
