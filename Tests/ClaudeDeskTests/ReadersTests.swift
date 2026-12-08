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
