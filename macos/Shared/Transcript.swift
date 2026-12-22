import Foundation

/// Incremental reader for a Claude transcript (`<session>.jsonl`).
///
/// Transcripts only ever grow by appended lines, so the accumulator remembers
/// how far it has read and, on the next refresh, parses only the new bytes.
/// That keeps live sessions cheap to watch even when their transcripts are big.
/// The first read goes through the file in chunks, so a long session (they
/// reach 60 MB and more) is counted in full without loading it all at once.
struct TranscriptAccumulator {
    static let chunkBytes = 8 * 1024 * 1024

    var offset: UInt64 = 0
    /// The session's own name (set by the user or the Claude app).
    var customTitle: String?
    var aiTitle: String?
    var firstPrompt: String?
    var promptCount = 0
    var costUSD = 0.0
    var lastModel = ""
    var lastContext = 0
    var cwd: String?
    var pricedIDs = Set<String>()

    var title: String? { customTitle ?? aiTitle ?? firstPrompt }

    /// Read whatever was appended since the last call. Returns false if the file
    /// shrank or was replaced (caller should start over with a fresh accumulator).
    mutating func advance(path: String, size: UInt64, chunk: Int = chunkBytes) -> Bool {
        if size < offset { return false }
        if size == offset { return true }
        guard let fh = FileHandle(forReadingAtPath: path) else { return true }
        defer { try? fh.close() }
        guard (try? fh.seek(toOffset: offset)) != nil else { return true }
        // Bytes read but not yet consumed: the start of a line that continues in
        // the next chunk. Only complete lines are consumed; a half-written last
        // line stays unread (offset doesn't pass it) and waits for the next call.
        var pending = Data()
        while true {
            let more: Bool = autoreleasepool {
                guard let data = try? fh.read(upToCount: chunk), !data.isEmpty else { return false }
                guard let lastNL = data.lastIndex(of: 0x0A) else { pending.append(data); return true }
                pending.append(data[data.startIndex...lastNL])
                for line in pending.split(separator: 0x0A, omittingEmptySubsequences: true) {
                    consume(line: Data(line))
                }
                offset += UInt64(pending.count)
                pending = Data(data[data.index(after: lastNL)...])
                return true
            }
            if !more { return true }
        }
    }

    mutating func consume(line: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if cwd == nil, let c = obj["cwd"] as? String, !c.isEmpty { cwd = c }
        switch obj["type"] as? String {
        case "custom-title":
            if let t = obj["customTitle"] as? String {
                let clean = sanitizeTitle(t, max: 80)
                customTitle = clean.isEmpty ? nil : clean
            }
        case "ai-title":
            if let t = obj["aiTitle"] as? String { aiTitle = sanitizeTitle(t, max: 80) }
        case "user":
            if let text = Self.promptText(obj) {
                promptCount += 1
                if firstPrompt == nil { firstPrompt = sanitizeTitle(text, max: 80) }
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

    /// The text of a prompt the person typed, or nil for everything else Claude
    /// records as a "user" turn: tool results, command output, notifications,
    /// messages from other sessions, and the summary written on compaction.
    static func promptText(_ obj: [String: Any]) -> String? {
        if obj["isMeta"] as? Bool == true || obj["isCompactSummary"] as? Bool == true { return nil }
        if let kind = (obj["origin"] as? [String: Any])?["kind"] as? String, kind != "human" { return nil }
        guard let content = (obj["message"] as? [String: Any])?["content"] else { return nil }
        let texts: [String]
        if let s = content as? String { texts = [s] } else {
            texts = (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
        }
        for raw in texts {
            var t = Substring(raw).trimmingPrefix(while: \.isWhitespace)
            // Context the app puts in front of the person's own words.
            while t.hasPrefix("<system-reminder>"), let end = t.range(of: "</system-reminder>") {
                t = t[end.upperBound...].trimmingPrefix(while: \.isWhitespace)
            }
            if t.isEmpty || t.hasPrefix("Caveat:") || t.hasPrefix("[Request interrupted") { continue }
            if t.hasPrefix("<pasted_content"), let end = t.firstIndex(of: ">") { t = t[t.index(after: end)...] }
            else if t.hasPrefix("<") { continue }
            return String(t)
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
