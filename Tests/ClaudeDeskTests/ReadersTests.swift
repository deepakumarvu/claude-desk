import Foundation
import Testing
@testable import ClaudeDesk

/// A transcript written to a fresh temp file (the readers cache by path, so each test gets its own).
private func transcript(_ lines: [[String: Any]], name: String = UUID().uuidString) -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-desk-tests-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name + ".jsonl")
    try! jsonl(lines).write(to: file)
    return file
}

private func jsonl(_ lines: [[String: Any]]) -> Data {
    Data(lines.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }.joined().utf8)
}

private func assistant(id: String, model: String = "claude-opus-5-5", at time: String,
                       usage: [String: Any] = ["input_tokens": 1_000_000]) -> [String: Any] {
    ["type": "assistant", "timestamp": time, "message": ["id": id, "model": model, "usage": usage, "content": []]]
}

private func info(_ file: URL) -> SessionInfo {
    SessionInfo(id: file.deletingPathExtension().lastPathComponent, title: "", cwd: "", modified: .now, file: file)
}

@Suite struct PricingTests {
    @Test func pricesFileLoadsAndPricesTheCurrentModels() {
        #expect(!Pricing.table.isEmpty)
        for model in ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"] {
            #expect(Pricing.rate(model, promptTokens: 0) != nil, "\(model) has no price")
        }
    }

    @Test func costCountsEachTokenKindAtItsRate() {
        // Opus 5.5: $4 in, $20 out, $0.20 cache read; 5-minute write 1.25× in, 1-hour write 2× in.
        let usage: [String: Any] = [
            "input_tokens": 1_000_000, "output_tokens": 1_000_000, "cache_read_input_tokens": 1_000_000,
            "cache_creation_input_tokens": 2_000_000,
            "cache_creation": ["ephemeral_5m_input_tokens": 1_000_000, "ephemeral_1h_input_tokens": 1_000_000],
        ]
        let expected: Double = 4 + 20 + 0.20 + 5 + 8
        let cost = Pricing.cost(model: "claude-opus-5-5", usage: usage) ?? 0
        #expect(abs(cost - expected) < 1e-9)
    }

    @Test func cacheWritesWithoutTheSplitCountAsFiveMinute() {
        let usage: [String: Any] = ["cache_creation_input_tokens": 1_000_000]
        #expect(Pricing.cost(model: "claude-opus-5-5", usage: usage) == 5)
    }

    @Test(arguments: [
        ("claude-fable-5-2", 8.0),        // not fable-5's $10: the longer name is listed first
        ("claude-fable-5", 10.0),
        ("claude-opus-5-5[1m]", 4.0),     // a context-size suffix still matches
        ("claude-sonnet-5-5", 2.0),
    ])
    func modelsMatchTheirOwnRow(model: String, input: Double) {
        #expect(Pricing.rate(model, promptTokens: 0)?.input == input)
    }

    @Test func haikuPromptsOver100kUseTheHigherRate() {
        #expect(Pricing.rate("claude-haiku-5-5", promptTokens: 100_000)?.input == 0.10)
        #expect(Pricing.rate("claude-haiku-5-5", promptTokens: 100_001)?.input == 0.50)
    }

    @Test func unknownModelHasNoPrice() {
        #expect(Pricing.cost(model: "claude-unknown-9", usage: ["input_tokens": 10]) == nil)
    }
}

@Suite struct DetailsTests {
    @Test func aMessageWrittenInSeveralRecordsIsCountedOnce() {
        // Claude writes one record per content block, each repeating the message's usage.
        let file = transcript([
            assistant(id: "m1", at: "2026-12-08T10:00:00.000Z"),
            assistant(id: "m1", at: "2026-12-08T10:00:01.000Z"),
            assistant(id: "m2", at: "2026-12-08T10:00:02.000Z"),
        ])
        #expect(Claude.details(of: file).cost == 8)   // 2 messages × 1M input × $4
    }

    @Test func syntheticAndUnpricedMessages() {
        let file = transcript([
            assistant(id: "m1", model: "<synthetic>", at: "2026-12-08T10:00:00.000Z"),
            assistant(id: "m2", model: "claude-unknown-9", at: "2026-12-08T10:00:01.000Z"),
        ])
        let details = Claude.details(of: file)
        #expect(details.cost == 0)
        #expect(details.unpricedModels)
    }

    @Test func subagentCostIsAddedButNotTheirTime() throws {
        let file = transcript([assistant(id: "m1", at: "2026-12-08T10:00:00.000Z"),
                               assistant(id: "m2", at: "2026-12-08T10:01:00.000Z")])
        let subagents = file.deletingPathExtension().appendingPathComponent("subagents")
        try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
        try jsonl([assistant(id: "s1", model: "claude-sonnet-5-5", at: "2026-12-08T10:00:10.000Z"),
                   assistant(id: "s2", model: "claude-sonnet-5-5", at: "2026-12-08T10:05:00.000Z")])
            .write(to: subagents.appendingPathComponent("agent-a.jsonl"))
        let details = Claude.details(of: file)
        let expected: Double = 8 + 4             // 2 × $4 Opus + 2 × $2 Sonnet
        #expect(details.cost == expected)
        #expect(details.workingSeconds == 60)     // the session's own minute only
    }

    @Test func workingTimeLeavesOutGapsOverFiveMinutes() {
        let file = transcript([
            assistant(id: "m1", at: "2026-12-08T10:00:00.000Z"),
            assistant(id: "m2", at: "2026-12-08T10:05:00.000Z"),   // 300 s: counted
            assistant(id: "m3", at: "2026-12-08T10:10:01.000Z"),   // 301 s: left out
            assistant(id: "m4", at: "2026-12-08T10:10:31.000Z"),   // 30 s: counted
        ])
        #expect(Claude.details(of: file).workingSeconds == 330)
    }

    @Test func readingAGrowingFileInPartsMatchesOneRead() throws {
        let lines: [[String: Any]] = [
            assistant(id: "m1", at: "2026-12-08T10:00:00.000Z"),
            ["type": "ai-title", "aiTitle": "First topic"],
            assistant(id: "m2", at: "2026-12-08T10:01:00.000Z"),
            ["type": "ai-title", "aiTitle": "Second topic"],
            assistant(id: "m3", at: "2026-12-08T10:02:00.000Z"),
        ]
        let whole = jsonl(lines)
        let once = transcript(lines)
        let growing = transcript([])
        try whole.prefix(whole.count / 2 + 7).write(to: growing)   // ends mid-line
        _ = Claude.details(of: growing)
        _ = Claude.pastTitles(info(growing))
        try whole.write(to: growing)
        let a = Claude.details(of: once), b = Claude.details(of: growing)
        #expect(a.cost == b.cost)
        #expect(a.workingSeconds == b.workingSeconds)
        #expect(a.model == b.model)
        #expect(Claude.pastTitles(info(growing)) == Claude.pastTitles(info(once)))
    }

    @Test func pastTitlesAreTheEarlierOnesAndARenameWins() {
        let file = transcript([
            ["type": "ai-title", "aiTitle": "First topic"],
            ["type": "ai-title", "aiTitle": "Second topic"],
            ["type": "custom-title", "customTitle": "My name"],
        ])
        #expect(Set(Claude.pastTitles(info(file))) == ["First topic", "Second topic"])
    }
}

@Suite struct DropTests {
    @Test func droppedPathsAreEscapedLikeATerminal() {
        #expect(DeskTerminalView.escaped("/Users/me/My Folder/a(1).png") == #"/Users/me/My\ Folder/a\(1\).png"#)
        #expect(DeskTerminalView.escaped("/plain/path") == "/plain/path")
    }

    @Test func tempFileIsCopiedAndOutlivesTheOriginal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        let temp = root.appendingPathComponent("TemporaryItems"), keep = root.appendingPathComponent("keep")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shot = temp.appendingPathComponent("Screenshot 7.30.12\u{202F}PM.png")
        try Data("png".utf8).write(to: shot)

        let kept = DeskTerminalView.kept(shot, tempRoot: temp.path, into: keep)
        try FileManager.default.removeItem(at: shot)   // what the screenshot preview does after the drag
        #expect(kept.deletingLastPathComponent().path == keep.path)
        #expect(kept.lastPathComponent.hasSuffix("Screenshot 7.30.12\u{202F}PM.png"))
        #expect(try Data(contentsOf: kept) == Data("png".utf8))
    }

    @Test func fileOutsideTempKeepsItsPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("notes.md")
        try Data("x".utf8).write(to: file)
        #expect(DeskTerminalView.kept(file, tempRoot: "/nowhere", into: root) == file)
        #expect(DeskTerminalView.kept(root, tempRoot: root.deletingLastPathComponent().path, into: root) == root)   // folders aren't copied
    }
}

@Suite struct StateFileTests {
    @Test func unreadableFileIsKeptAsideNotLost() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("state.json")
        try Data(#"{"projects": {broken"#.utf8).write(to: file)

        let state = DeskState.load(from: file)

        #expect(state.projects.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("state.broken-") }
        #expect(kept.count == 1)
        #expect(try String(contentsOf: dir.appendingPathComponent(kept[0]), encoding: .utf8) == #"{"projects": {broken"#)
    }

    @Test func missingFileStartsEmptyWithoutComplaint() {
        DeskState.loadProblem = nil
        let state = DeskState.load(from: URL(fileURLWithPath: "/nonexistent/claude-desk-state.json"))
        #expect(state.projects.isEmpty)
        #expect(DeskState.loadProblem == nil)
    }
}

@Suite struct TurnEndedTests {
    private func file(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test(arguments: [
        // The turn's end marker after the last message: over, even if Claude still calls it busy.
        (["{\"type\":\"assistant\"}", "{\"type\":\"system\",\"subtype\":\"stop_hook_summary\"}",
          "{\"type\":\"system\",\"subtype\":\"turn_duration\"}"], true),
        // Records that aren't messages after the marker don't reopen it.
        (["{\"type\":\"system\",\"subtype\":\"turn_duration\"}", "{\"type\":\"data-flow-records\"}"], true),
        // A message after the marker (a job finished and woke Claude up): working again.
        (["{\"type\":\"system\",\"subtype\":\"turn_duration\"}", "{\"type\":\"user\"}"], false),
        // Escape: Claude writes the interrupt as a user record; the turn is over.
        (["{\"type\":\"user\",\"message\":{\"content\":\"hi\"}}",
          "{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"[Request interrupted by user]\"}]}}"], true),
        (["{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"[Request interrupted by user for tool use]\"}]}}"], true),
        // Mid-turn: tool calls going on.
        (["{\"type\":\"user\"}", "{\"type\":\"assistant\"}"], false),
    ])
    func turnEnded(lines: [String], ended: Bool) throws {
        let url = try file(lines); defer { try? FileManager.default.removeItem(at: url) }
        #expect(Claude.turnEnded(url) == ended)
    }
}

@Suite struct SearchTests {
    let levels = [["TPD-10514 export count", "Personal"], ["old name"], ["/Users/me/Desktop/dev", "a1b2c3"]]

    @Test(arguments: [
        (["export"], 0), (["personal", "tpd"], 0),   // title and project
        (["old"], 1), (["export", "old"], 1),         // a word only in an older title
        (["desktop"], 2), (["a1b2"], 2),              // folder or id only
    ])
    func level(_ words: [String], _ expected: Int) {
        #expect(DeskModel.matchLevel(words, in: levels) == expected)
    }

    @Test func wordNowhereIsNoMatch() {
        #expect(DeskModel.matchLevel(["export", "zebra"], in: levels) == nil)
    }
}

@Suite struct StatusMarkTests {
    typealias Mark = DeskModel.StatusMark

    @Test(arguments: [
        ("busy", false, false, Mark.working),                 // mid-turn
        ("busy", true, false, Mark.job(yourTurn: false)),     // turn over, a background job still running
        ("busy", true, true, Mark.job(yourTurn: true)),
        ("waiting", false, false, Mark.asking),               // stopped on a permission prompt
        ("waiting", false, true, Mark.asking),                // asking wins over "your turn"
        ("idle", false, true, Mark.yourTurn),
        ("idle", false, false, Mark.idle),
        ("something-new", false, false, Mark.idle),           // an unknown word never spins
    ])
    func mark(_ status: String, _ turnEnded: Bool, _ yourTurn: Bool, _ expected: Mark) {
        #expect(DeskModel.mark(status: status, turnEnded: turnEnded, yourTurn: yourTurn) == expected)
    }

    @Test func notRunningHasNoMark() {
        #expect(DeskModel.mark(status: nil, turnEnded: false, yourTurn: true) == nil)
    }
}

@Suite struct OldVersionTests {
    let v = "/Users/me/.local/share/claude/versions/"

    @Test func olderRunningVersionIsNamed() {
        #expect(Claude.oldVersion(running: v + "2.1.339", installed: v + "2.1.340") == "2.1.339")
    }

    // Since 2.1.347 each version is an app bundle under versions/bundles (the mark was missing for them).
    @Test func bundledVersionsAreCompared() {
        let b = v + "bundles/"
        #expect(Claude.oldVersion(running: b + "2.1.347@868551ef31b5.f7ee5573/claude.app/Contents/MacOS/claude",
                                  installed: b + "2.1.348@bfb4dc495c2b.6dbed320/claude.app/Contents/MacOS/claude") == "2.1.347")
        #expect(Claude.oldVersion(running: v + "2.1.346",
                                  installed: b + "2.1.348@bfb4dc495c2b.6dbed320/claude.app/Contents/MacOS/claude") == "2.1.346")
        #expect(Claude.oldVersion(running: b + "2.1.348@x/claude.app/Contents/MacOS/claude",
                                  installed: b + "2.1.348@y/claude.app/Contents/MacOS/claude") == nil)
    }

    @Test(arguments: [
        ("/Users/me/.local/share/claude/versions/2.1.340", "/Users/me/.local/share/claude/versions/2.1.340"),  // up to date
        ("/opt/homebrew/Cellar/claude/2.1.339/bin/claude", "/Users/me/.local/share/claude/versions/2.1.340"), // not a versioned install
    ])
    func noMark(_ running: String, _ installed: String) {
        #expect(Claude.oldVersion(running: running, installed: installed) == nil)
    }
}

@Suite struct CopiedFromTests {
    func derived(_ sessions: [[String: String]]) -> [String: Any] { ["type": "derived-from", "v": 1, "sessions": sessions] }

    @Test func resumeIntoACopyNamesTheOriginal() {
        let records = [derived([["id": "orig", "via": "resume"], ["id": "other", "via": "launch", "started": "orig"]])]
        #expect(Claude.copiedFrom(records, own: "copy") == "orig")
    }

    @Test(arguments: [
        [["id": "old", "via": "compact"]],   // compaction is not a copy
        [["id": "me", "via": "resume"]],     // resumed into itself
        [["id": "x", "via": "launch"]],      // started by another session
    ])
    func notACopy(_ sessions: [[String: String]]) {
        #expect(Claude.copiedFrom([derived(sessions)], own: "me") == nil)
    }
}

@Suite struct StopReasonTests {
    // Lines as Claude's background service writes them.
    static let log = """
    [2026-11-09T07:32:58.995Z] [bg] bg claimed-spare a3ac1acd (slash)
    [2026-11-09T15:33:15.416Z] [bg] bg retire a3ac1acd: idle-prompt, idle 8h
    [2026-11-09T15:33:16.304Z] [bg] bg settled a3ac1acd (done)
    [2026-11-10T09:47:36.137Z] [bg] bg claimed-spare a3ac1acd (fleet)
    [2026-11-10T13:52:42.208Z] [bg] bg retire a3ac1acd: settled, idle 4h [low memory]
    [2026-11-10T13:52:59.985Z] [bg] bg settled a3ac1acd (done)
    [2026-11-11T06:28:57.253Z] [bg] bg retire 03a8692e: settled, idle 12h
    [2026-11-11T06:28:58.542Z] [bg] bg settled 03a8692e (done)
    [2026-12-07T19:37:10.377Z] [bg] bg claimed-spare 9db30c97 (fleet)
    [2026-12-07T19:44:46.770Z] [bg] bg settled 9db30c97 (killed)
    [2026-12-07T19:50:00.000Z] [bg] bg claimed-spare 5fde3c83 (shell)
    """

    @Test(arguments: [
        ("a3ac1acd", "Claude stopped it to free memory (it was idle 4h)."),   // the last stop counts
        ("03a8692e", "Claude stopped it after it sat idle 12h."),
        ("9db30c97", "It was stopped with `claude stop` (from a terminal or another app)."),
    ])
    func reason(_ id: String, _ expected: String) {
        #expect(Claude.stopReason(log: Self.log, shortId: id) == expected)
    }

    @Test(arguments: ["5fde3c83", "ffffffff"])   // still running / not in the log
    func noReason(_ id: String) {
        #expect(Claude.stopReason(log: Self.log, shortId: id) == nil)
    }
}

@Suite struct LocalFileLinkTests {
    let files: Set<String> = ["/Users/me/Downloads/report.html", "/Users/me/a.swift", NSHomeDirectory() + "/notes.md"]
    @Test(arguments: [
        ("/Users/me/Downloads/report.html.", "/Users/me/Downloads/report.html"),   // full stop after it
        ("/Users/me/Downloads/report.html", "/Users/me/Downloads/report.html"),
        ("/Users/me/Downloads/report.html),", "/Users/me/Downloads/report.html"),
        ("/Users/me/a.swift:12:4", "/Users/me/a.swift"),
        ("file:///Users/me/a.swift", "/Users/me/a.swift"),
        ("~/notes.md.", NSHomeDirectory() + "/notes.md"),
    ])
    func opens(_ link: String, _ path: String) {
        #expect(DeskTerminalView.localFile(link, exists: files.contains)?.path == path)
    }

    @Test(arguments: ["/Users/me/missing.html", "Downloads/report.html", "https://example.com/a"])
    func leavesAlone(_ link: String) {
        #expect(DeskTerminalView.localFile(link, exists: files.contains) == nil)
    }

    // Claude writes paths relative to the session's folder; they arrive with or without a leading "/".
    @Test(arguments: [
        ("/work-docs/plans/a.md", "/Users/me/dev/work-docs/plans/a.md"),
        ("work-docs/plans/a.md.", "/Users/me/dev/work-docs/plans/a.md"),
        ("/Users/me/a.swift", "/Users/me/a.swift"),                          // a real absolute path still wins
    ])
    func insideTheSessionFolder(_ link: String, _ path: String) {
        let files = self.files.union(["/Users/me/dev/work-docs/plans/a.md"])
        #expect(DeskTerminalView.localFile(link, folder: "/Users/me/dev", exists: files.contains)?.path == path)
    }
}

@Suite struct SessionLinkTests {
    typealias Action = DeskModel.LinkAction
    @Test(arguments: [
        ("claudedesk://open/1CC55286-0757-4f8b-949f-171519d7f0b3", .open("1cc55286-0757-4f8b-949f-171519d7f0b3")),
        ("claudedesk://open/1cc55286", nil),                              // short ids could match two
        ("claudedesk://delete/1cc55286-0757-4f8b-949f-171519d7f0b3", nil),
        ("https://open/1cc55286-0757-4f8b-949f-171519d7f0b3", nil),
        ("claudedesk://new?prompt=Check%20TPD-1%20it's%20%22odd%22&cwd=/Users/me/dev&title=TPD-1",
         .start(prompt: "Check TPD-1 it's \"odd\"", cwd: "/Users/me/dev", title: "TPD-1")),
        ("claudedesk://new?prompt=hi&cwd=relative/dir", .start(prompt: "hi", cwd: nil, title: nil)),   // only absolute folders
        ("claudedesk://new?prompt=%20%20", nil),
        ("claudedesk://new", nil),
    ] as [(String, Action?)])
    func reads(_ link: String, _ action: Action?) {
        #expect(DeskModel.linkAction(link) == action)
    }
}

@Suite struct IdleBackgroundTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)
    @Test(arguments: [
        ("idle", 3600.0, true),          // an hour with nothing new
        ("idle", 3599.0, false),
        ("busy", 7200.0, false),         // still working
        (nil, 7200.0, false),
    ] as [(String?, Double, Bool)])
    func stops(_ status: String?, _ secondsAgo: Double, _ expected: Bool) {
        #expect(DeskModel.idleLongEnough(status: status, lastMessage: Self.now.addingTimeInterval(-secondsAgo), now: Self.now) == expected)
    }

    @Test func noTranscriptYetIsLeftAlone() {
        #expect(!DeskModel.idleLongEnough(status: "idle", lastMessage: nil, now: Self.now))
    }
}

@Suite struct LastReplyTests {
    static func reply(_ blocks: [[String: Any]]) -> [String: Any] { ["type": "assistant", "message": ["content": blocks]] }

    @Test func takesTheNewestReplyWithText() {
        let records: [[String: Any]] = [   // newest first
            Self.reply([["type": "tool_use", "name": "Bash"]]),                       // the self-stop call: no text
            ["type": "user", "message": ["content": "tool result"]],
            Self.reply([["type": "text", "text": "\n## **Posted 3 comments** on #187\nDetails below"]]),
            Self.reply([["type": "text", "text": "Starting the review"]]),
        ]
        #expect(Claude.firstLineOfLastReply(records) == "Posted 3 comments on #187")
    }

    @Test func noReplyYet() {
        #expect(Claude.firstLineOfLastReply([["type": "user", "message": ["content": "hi"]]]) == nil)
    }
}

@Suite struct TextFileTests {
    @Test(arguments: [("plan.md", true), ("main.go", true), ("app.py", true), ("data.json", true), ("x.yaml", true), ("App.tsx", true), ("x.proto", true), ("go.mod", true),
                      ("page.html", false), ("shot.png", false), ("doc.pdf", false), ("Makefile", false)])
    func opensInZed(_ name: String, _ text: Bool) {
        #expect(DeskTerminalView.isText(URL(fileURLWithPath: "/tmp/" + name)) == text)
    }
}

@Suite struct LineJumpTests {
    @Test(arguments: [("/x/main.go:42", ":42"), ("main.go:42:7", ":42:7"), ("main.go:42.", ":42"), ("(main.go:9)", ":9"),
                      ("main.go", nil), ("/x/plan.md", nil)] as [(String, String?)])
    func lineFromLink(_ link: String, _ line: String?) {
        #expect(DeskTerminalView.lineSuffix(link) == line)
    }
}

@Suite struct WorktreeNameTests {
    @Test(arguments: [("/d/dev/ai-agent-controller/.claude/worktrees/TPD-10523-runner-steps", "TPD-10523-runner-steps"),
                      ("/d/dev/repo/.claude/worktrees/x/sub/dir", "x"),
                      ("/d/dev", nil), ("/d/dev/repo/.claude", nil)] as [(String, String?)])
    func nameFromFolder(_ cwd: String, _ name: String?) {
        #expect(Claude.worktreeName(cwd) == name)
    }
}

@Suite struct NextWaitingTests {
    @Test func openTabsComeFirstInTabOrder() {
        #expect(DeskModel.nextWaiting(tabOrder: ["a", "b", "c"], waiting: ["c", "b", "z"]) == "b")
    }
    @Test func noTabWaitingFallsBackToAnyWaiting() {
        #expect(DeskModel.nextWaiting(tabOrder: ["a"], waiting: ["z"]) == "z")
        #expect(DeskModel.nextWaiting(tabOrder: ["a"], waiting: []) == nil)
    }
}

@Suite struct MovedFolderTests {
    @Test(arguments: [("/d/dev/helm-charts", "/d/dev", "helm-charts"), ("/d/dev/repo/sub/x", "/d/dev", "repo"),
                      ("/d/dev", "/d/dev", nil), ("/d/dev/", "/d/dev", nil), ("/other/place", "/d/dev", "place")] as [(String, String, String?)])
    func folderName(_ cwd: String, _ start: String, _ name: String?) {
        #expect(Claude.movedFolder(cwd, from: start) == name)
    }
}

@Suite struct ResumeTests {
    private func run(_ sessionId: String, _ short: String, kind: String = "background", state: String? = "working") -> RunningSession {
        RunningSession(id: short, sessionId: sessionId, kind: kind, pid: 1, cwd: nil, startedAt: nil, name: nil, status: nil, state: state)
    }
    @Test func stillRunningAfterRespawnAttachesInsteadOfCopying() {
        #expect(DeskModel.liveBackgroundId(of: "s1", in: [run("s0", "aaa"), run("s1", "bbb")]) == "bbb")
    }
    @Test func stoppedOrInteractiveOrMissingResumes() {
        #expect(DeskModel.liveBackgroundId(of: "s1", in: [run("s1", "bbb", state: "stopped")]) == nil)
        #expect(DeskModel.liveBackgroundId(of: "s1", in: [run("s1", "bbb", kind: "interactive")]) == nil)
        #expect(DeskModel.liveBackgroundId(of: "s1", in: []) == nil)
    }
}

@Suite struct QuietTests {
    @Test(arguments: [(599.0, false), (600.0, true), (3600.0, true), (0.0, false)])
    func tenMinutesWithoutAMessage(_ seconds: Double, _ quiet: Bool) {
        let now = Date()
        #expect(DeskModel.quietLongEnough(lastWrite: now.addingTimeInterval(-seconds), now: now) == quiet)
    }
}

@Suite struct IdleRunTests {
    private func transcript(_ lines: [String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    @Test func aRunThatOnlyRepliedDidNothing() throws {
        let file = try transcript([#"{"type":"user","message":{"role":"user","content":"Reply test3 ok"}}"#,
                                   #"{"type":"assistant","message":{"content":[{"type":"text","text":"test3 ok"}]}}"#])
        #expect(!Claude.madeToolCalls(file))
    }
    @Test func aRunWithAToolCallDidWork() throws {
        let file = try transcript([#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{}}]}}"#])
        #expect(Claude.madeToolCalls(file))
    }
    @Test func anUnreadableFileIsKept() {
        #expect(Claude.madeToolCalls(URL(fileURLWithPath: "/no/such/file.jsonl")))
    }
}

@Suite struct TerminalPanelTests {
    @Test(arguments: [(false, false, true), (false, true, true), (true, false, true), (true, true, false)])
    func closesOnlyWhenTheTerminalIsOnScreen(_ shellOn: Bool, _ panelOpen: Bool, _ opens: Bool) {
        #expect(DeskModel.opensTerminal(shellOn: shellOn, panelOpen: panelOpen) == opens)
    }
}

@Suite struct LocalServersTests {
    @Test func onlyServersOnThisMacAreWaitedFor() {
        let config = Data(#"{"mcpServers":{"a":{"type":"http","url":"http://127.0.0.1:8770/a/mcp"},"b":{"type":"http","url":"http://localhost:9000/mcp"},"c":{"type":"http","url":"https://mcp.example.com/mcp"},"d":{"command":"npx"}}}"#.utf8)
        #expect(LocalServers.ports(config: config) == [8770, 9000])
        #expect(LocalServers.ports(config: Data("not json".utf8)) == [])
    }

    /// A socket on `port` (0: any free one) of this Mac, and the port it got.
    private func bound(_ port: UInt16) -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(fd, $0, size); _ = getsockname(fd, $0, &size) }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// A server that starts late is waited for; one that never starts gives up at the limit.
    @Test func waitsForALateServerAndGivesUpOnADeadOne() async {
        let free = bound(0)
        close(free.fd)   // nothing on that port now, like a server that hasn't started
        let start = Date()
        await LocalServers.waitUntilUp([free.port], limit: 0.6)
        #expect(!LocalServers.isUp(free.port) && Date().timeIntervalSince(start) >= 0.6)
        let late = Task.detached { () -> Int32 in
            try? await Task.sleep(nanoseconds: 700_000_000)
            let server = bound(free.port)
            listen(server.fd, 8)
            return server.fd
        }
        await LocalServers.waitUntilUp([free.port], limit: 10)
        #expect(LocalServers.isUp(free.port) && Date().timeIntervalSince(start) < 5)
        close(await late.value)
    }
}
