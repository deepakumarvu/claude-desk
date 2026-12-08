// API-price estimate for a session's tokens. Sessions run on a subscription, so nothing here is billed:
// it says what the same tokens would cost at Anthropic's public per-token API prices.
// The prices live in prices.json at the repo root (copied into the app by make-app.sh).
import Foundation

enum Pricing {
    /// Dollars per million tokens. Cache writes: 5-minute 1.25× input, 1-hour 2× input.
    struct Rate: Decodable { let input, output, cacheRead: Double }

    struct Model: Decodable {
        let match: [String]
        let input, output, cacheRead: Double
        let above100k: Rate?
    }

    struct Table: Decodable { let models: [Model] }

    static let table: [Model] = load()

    /// The app's copy, or the repo's for a debug build run from .build.
    private static func load() -> [Model] {
        let bundled = Bundle.main.url(forResource: "prices", withExtension: "json")
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("prices.json")
        guard let data = [bundled, repo].compactMap({ $0 }).lazy.compactMap({ try? Data(contentsOf: $0) }).first,
              let table = try? JSONDecoder().decode(Table.self, from: data) else {
            NSLog("prices.json missing or unreadable: costs show as unpriced")
            return []
        }
        return table.models
    }

    /// nil for a model without a known price (the estimate then says so).
    static func rate(_ model: String, promptTokens: Int, in models: [Model] = table) -> Rate? {
        let id = model.replacingOccurrences(of: "claude-", with: "")
        func has(_ p: String) -> Bool { id == p || id.hasPrefix(p + "-") || id.hasPrefix(p + "[") }
        guard let entry = models.first(where: { $0.match.contains(where: has) }) else { return nil }
        if promptTokens > 100_000, let above = entry.above100k { return above }
        return Rate(input: entry.input, output: entry.output, cacheRead: entry.cacheRead)
    }

    /// Cost of one message's usage, or nil when the model has no known price.
    static func cost(model: String, usage: [String: Any], in models: [Model] = table) -> Double? {
        let input = usage["input_tokens"] as? Int ?? 0
        let output = usage["output_tokens"] as? Int ?? 0
        let read = usage["cache_read_input_tokens"] as? Int ?? 0
        let written = usage["cache_creation_input_tokens"] as? Int ?? 0
        let split = usage["cache_creation"] as? [String: Any]
        let hour = split?["ephemeral_1h_input_tokens"] as? Int ?? 0
        let fiveMin = split == nil ? written : (split?["ephemeral_5m_input_tokens"] as? Int ?? 0)
        guard let r = rate(model, promptTokens: input + read + written, in: models) else { return nil }
        let dollars = Double(input) * r.input + Double(output) * r.output + Double(read) * r.cacheRead
            + Double(fiveMin) * r.input * 1.25 + Double(hour) * r.input * 2
        return dollars / 1_000_000
    }
}
