import Foundation

/// Cost estimation from public per-model token rates (USD per million tokens).
/// An estimate: excludes batch/priority pricing and may drift.
enum Cost {
    struct Rates { let input: Double; let output: Double }

    static func rates(for model: String) -> Rates {
        if model.hasPrefix("claude-fable") || model.hasPrefix("claude-mythos") { return Rates(input: 10, output: 50) }
        if model.hasPrefix("claude-sonnet") { return Rates(input: 3, output: 15) }
        if model.hasPrefix("claude-haiku") { return Rates(input: 1, output: 5) }
        return Rates(input: 5, output: 25) // opus + fallback
    }

    /// Price one assistant turn's `usage` object. Server-side tool loops report
    /// per-iteration usage in `iterations`; price those when present.
    static func turnCost(model: String, usage: [String: Any]) -> Double {
        let r = rates(for: model)
        if let iters = usage["iterations"] as? [[String: Any]], !iters.isEmpty {
            return iters.reduce(0) { $0 + price(r, $1) }
        }
        return price(r, usage)
    }

    private static func num(_ d: [String: Any], _ k: String) -> Double {
        (d[k] as? NSNumber)?.doubleValue ?? 0
    }

    private static func price(_ r: Rates, _ u: [String: Any]) -> Double {
        let input = num(u, "input_tokens")
        let output = num(u, "output_tokens")
        let cacheRead = num(u, "cache_read_input_tokens")
        var w5 = 0.0, w1h = 0.0
        if let c = u["cache_creation"] as? [String: Any] {
            w5 = num(c, "ephemeral_5m_input_tokens")
            w1h = num(c, "ephemeral_1h_input_tokens")
        } else {
            w5 = num(u, "cache_creation_input_tokens")
        }
        return (input * r.input + output * r.output + cacheRead * r.input * 0.1
                + w5 * r.input * 1.25 + w1h * r.input * 2.0) / 1_000_000
    }

    static func contextTokens(_ u: [String: Any]) -> Int {
        Int((num(u, "input_tokens") + num(u, "cache_read_input_tokens") + num(u, "cache_creation_input_tokens")).rounded())
    }

    static func formatUSD(_ usd: Double) -> String {
        if usd <= 0 { return "$0.00" }
        if usd < 0.005 { return "<$0.01" }
        return String(format: "$%.2f", usd)
    }

    /// `claude-opus-4-8[1m]` → `Opus 4.8`; `claude-3-5-sonnet-2024…` → `Sonnet 3.5`.
    static func modelLabel(_ model: String) -> String {
        if model.isEmpty { return "" }
        let base = String(model.split(separator: "[", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(model))
        let core: String
        if let r = base.range(of: "claude-") { core = String(base[r.upperBound...]) } else { core = base }
        let tokens = core.split(separator: "-").map(String.init).filter { !$0.isEmpty }
        if tokens.isEmpty { return base }
        let isDigits: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }
        let family = tokens.first { !isDigits($0) }
        let version = tokens.filter { $0.count <= 2 && isDigits($0) }.prefix(2)
        guard let fam = family else { return version.joined(separator: ".") }
        var out = fam.prefix(1).uppercased() + fam.dropFirst()
        if !version.isEmpty { out += " " + version.joined(separator: ".") }
        return out
    }

    enum Family: String { case opus, sonnet, haiku, fable, generic }

    static func family(_ model: String) -> Family {
        let m = model.lowercased()
        if m.contains("opus") { return .opus }
        if m.contains("sonnet") { return .sonnet }
        if m.contains("haiku") { return .haiku }
        if m.contains("fable") || m.contains("mythos") { return .fable }
        return .generic
    }

    static func contextWindow(_ model: String) -> Int {
        switch family(model) {
        case .opus, .sonnet, .fable: return 1_000_000
        default: return 200_000
        }
    }

    static func contextPct(tokens: Int, model: String) -> Int? {
        guard tokens > 0 else { return nil }
        let pct = (Double(tokens) / Double(contextWindow(model)) * 100).rounded()
        return Int(min(max(pct, 0), 100))
    }

    static func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))K" }
        return "\(n)"
    }
}
