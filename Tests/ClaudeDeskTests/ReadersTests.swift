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

@Suite struct DiffTests {
    private func repo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for args in [["init", "-q"], ["config", "user.email", "t@t"], ["config", "user.name", "t"]] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = args
            p.currentDirectoryURL = dir; try p.run(); p.waitUntilExit()
        }
        return dir
    }

    private func commit(_ dir: URL) throws {
        for args in [["add", "-A"], ["commit", "-qm", "x"]] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = args
            p.currentDirectoryURL = dir; try p.run(); p.waitUntilExit()
        }
    }

    @Test func changedLinesAreMarkedAndHeadersDropped() throws {
        let dir = try repo(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "one\ntwo\n".write(to: file, atomically: true, encoding: .utf8)
        try commit(dir)
        try "one\nTWO\n".write(to: file, atomically: true, encoding: .utf8)

        let html = Diff.html(file.path)

        #expect(html.contains("<div class=\"del\">-two</div>"))
        #expect(html.contains("<div class=\"add\">+TWO</div>"))
        #expect(html.contains("<div class=\"same\"> one</div>"))
        #expect(!html.contains("diff --git"))
        #expect(!html.contains("+++ "))
    }

    @Test func untrackedFileShowsAsAllNew() throws {
        let dir = try repo(); defer { try? FileManager.default.removeItem(at: dir) }
        try "seed".write(to: dir.appendingPathComponent("seed"), atomically: true, encoding: .utf8)
        try commit(dir)
        let file = dir.appendingPathComponent("new.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        let html = Diff.html(file.path)

        #expect(html.contains("New file, not in git yet."))
        #expect(html.contains("<div class=\"add\">+hello</div>"))
    }

    @Test func unchangedTrackedFileSaysSo() throws {
        let dir = try repo(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "same".write(to: file, atomically: true, encoding: .utf8)
        try commit(dir)
        #expect(Diff.html(file.path).contains("No changes since the last commit."))
    }

    @Test func fileOutsideGitSaysSo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        #expect(Diff.html(file.path).contains("Not in a git repository"))
    }
}

@Suite struct OutputsTests {
    @Test func groupsByFolderNewestFirstWithRelativeLabels() {
        let files = ["/w/app/a/README.md", "/w/app/b/README.md", "/w/app/x.txt", "/w/app/a/c.swift", "/other/z.md"]

        let groups = Outputs.grouped(files, base: "/w/app")

        #expect(groups.map(\.label) == ["/other", "a", "app", "b"])
        #expect(groups.map(\.files) == [["/other/z.md"], ["/w/app/a/c.swift", "/w/app/a/README.md"], ["/w/app/x.txt"], ["/w/app/b/README.md"]])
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
