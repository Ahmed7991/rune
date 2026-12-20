import Foundation

/// Incremental reader for a Claude transcript (`<session>.jsonl`).
///
/// Transcripts only ever grow by appended lines, so the accumulator remembers
/// how far it has read and, on the next refresh, parses only the new bytes.
/// That keeps live sessions cheap to watch even when their transcripts are big.
struct TranscriptAccumulator {
    static let maxBytes: UInt64 = 25 * 1024 * 1024

    var offset: UInt64 = 0
    var aiTitle: String?
    var firstPrompt: String?
    var promptCount = 0
    var costUSD = 0.0
    var lastModel = ""
    var lastContext = 0
    var cwd: String?
    var pricedIDs = Set<String>()

    var title: String? { aiTitle ?? firstPrompt }

    /// Read whatever was appended since the last call. Returns false if the file
    /// shrank or was replaced (caller should start over with a fresh accumulator).
    mutating func advance(path: String, size: UInt64) -> Bool {
        if size < offset { return false }
        if size > Self.maxBytes { return true } // too big to scan; keep what we have
        if size == offset { return true }
        guard let fh = FileHandle(forReadingAtPath: path) else { return true }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: offset)
            guard let data = try fh.readToEnd(), !data.isEmpty else { return true }
            // Only consume complete lines; a half-written last line waits.
            guard let lastNL = data.lastIndex(of: 0x0A) else { return true }
            let complete = data[data.startIndex...lastNL]
            for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
                consume(line: Data(line))
            }
            offset += UInt64(complete.count)
        } catch {
            return true
        }
        return true
    }

    mutating func consume(line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if cwd == nil, let c = obj["cwd"] as? String, !c.isEmpty { cwd = c }
        switch obj["type"] as? String {
        case "ai-title":
            if let t = obj["aiTitle"] as? String { aiTitle = sanitizeTitle(t, max: 80) }
        case "user":
            if let text = Self.userText(obj) {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !t.hasPrefix("<") && !t.hasPrefix("Caveat:") {
                    promptCount += 1
                    if firstPrompt == nil { firstPrompt = sanitizeTitle(t, max: 80) }
                }
            }
        case "assistant":
            let message = obj["message"] as? [String: Any]
            let model = message?["model"] as? String
            if model == "<synthetic>" { return }
            let usage = message?["usage"] as? [String: Any]
            // A message streamed as several records repeats its usage; price it once.
            let first: Bool
            if let id = message?["id"] as? String { first = pricedIDs.insert(id).inserted } else { first = true }
            if first, let model, let usage { costUSD += Cost.turnCost(model: model, usage: usage) }
            if let model { lastModel = model }
            if let usage { lastContext = Cost.contextTokens(usage) }
        default:
            break
        }
    }

    static func userText(_ obj: [String: Any]) -> String? {
        guard let content = (obj["message"] as? [String: Any])?["content"] else { return nil }
        if let s = content as? String { return s }
        for block in content as? [[String: Any]] ?? [] where block["type"] as? String == "text" {
            if let t = block["text"] as? String { return t }
        }
        return nil
    }
}

/// Bound and sanitize untrusted text for display: drop control and
/// bidi-override characters, collapse whitespace, cut to `max` with an ellipsis.
func sanitizeTitle(_ s: String, max: Int) -> String {
    let cleaned = s.unicodeScalars.filter { sc in
        switch sc.value {
        case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069: return false // zero-width & bidi overrides
        default: break
        }
        if CharacterSet.whitespacesAndNewlines.contains(sc) { return true }
        return !CharacterSet.controlCharacters.contains(sc)
    }
    let flat = String(String.UnicodeScalarView(cleaned))
        .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    if flat.count <= max { return flat }
    return String(flat.prefix(max)).trimmingCharacters(in: .whitespaces) + "…"
}

func shortSessionLabel(_ id: String) -> String { "session \(id.prefix(8))" }
