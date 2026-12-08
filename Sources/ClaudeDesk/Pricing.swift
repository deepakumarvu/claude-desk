// API-price estimate for a session's tokens. Sessions run on a subscription, so nothing here is billed:
// it says what the same tokens would cost at Anthropic's public per-token API prices.
import Foundation

enum Pricing {
    /// Dollars per million tokens. Cache writes: 5-minute 1.25× input, 1-hour 2× input.
    struct Rate { let input, output, cacheRead: Double }

    /// nil for a model without a known price (the estimate then says so).
    static func rate(_ model: String, promptTokens: Int) -> Rate? {
        let m = model.replacingOccurrences(of: "claude-", with: "")
        func has(_ p: String) -> Bool { m == p || m.hasPrefix(p + "-") || m.hasPrefix(p + "[") }
        if has("opus-5-5") { return Rate(input: 4, output: 20, cacheRead: 0.20) }
        if has("fable-5-2") || has("mythos-5-2") { return Rate(input: 8, output: 40, cacheRead: 0.20) }
        if has("fable-5-1") || has("mythos-5-1") { return Rate(input: 10, output: 50, cacheRead: 0.25) }
        if has("fable-5") || has("mythos-5") { return Rate(input: 10, output: 50, cacheRead: 1) }
        if has("opus-5") || has("opus-4-8") { return Rate(input: 5, output: 25, cacheRead: 0.5) }
        if has("sonnet-5-5") { return Rate(input: 2, output: 10, cacheRead: 0.10) }
        if has("sonnet-5") { return Rate(input: 2, output: 10, cacheRead: 0.20) }
        if has("haiku-5-5") {
            return promptTokens <= 100_000 ? Rate(input: 0.10, output: 0.50, cacheRead: 0.01)
                                           : Rate(input: 0.50, output: 2.50, cacheRead: 0.05)
        }
        return nil
    }

    /// Cost of one message's usage, or nil when the model has no known price.
    static func cost(model: String, usage: [String: Any]) -> Double? {
        let input = usage["input_tokens"] as? Int ?? 0
        let output = usage["output_tokens"] as? Int ?? 0
        let read = usage["cache_read_input_tokens"] as? Int ?? 0
        let written = usage["cache_creation_input_tokens"] as? Int ?? 0
        let split = usage["cache_creation"] as? [String: Any]
        let hour = split?["ephemeral_1h_input_tokens"] as? Int ?? 0
        let fiveMin = split == nil ? written : (split?["ephemeral_5m_input_tokens"] as? Int ?? 0)
        guard let r = rate(model, promptTokens: input + read + written) else { return nil }
        let dollars = Double(input) * r.input + Double(output) * r.output + Double(read) * r.cacheRead
            + Double(fiveMin) * r.input * 1.25 + Double(hour) * r.input * 2
        return dollars / 1_000_000
    }
}
