import Foundation

// rune-helper — the tiny headless companion Rune.app installs into
// ~/.claude/rune-hooks/ when you opt in from Settings.
//
//   rune-helper hook <prompt|stop|notify>   (Claude Code hook; event JSON on stdin)
//   rune-helper statusline                  (statusLine segment; status JSON on stdin)
//
// Contract: a hook must NEVER break Claude. Every path exits 0 and writes
// nothing it isn't sure about.

func readStdin(limit: Int = 1_000_000) -> Data {
    var data = Data()
    while data.count < limit {
        let chunk = FileHandle.standardInput.availableData
        if chunk.isEmpty { break }
        data.append(chunk)
    }
    return data
}

func clean(_ s: String?, _ n: Int) -> String {
    let flat = (s ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return flat.count > n ? String(flat.prefix(n - 1)) + "…" : flat
}

func firstMatch(_ pattern: String, in text: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
          m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
    return String(text[r])
}

func runHook(role: String) {
    guard let ev = try? JSONSerialization.jsonObject(with: readStdin()) as? [String: Any],
          let sid = ev["session_id"] as? String, isValidSessionID(sid) else { return }

    var phase: HookPhase
    var hint = ""
    switch role {
    case "prompt":
        phase = .working
        hint = clean(ev["prompt"] as? String, 80)
    case "stop":
        phase = .finished
    case "notify":
        let nt = ev["notification_type"] as? String ?? ""
        let msg = ev["message"] as? String ?? ""
        if !nt.isEmpty {
            switch nt {
            case "permission_prompt", "elicitation_dialog":
                phase = .awaitingPermission
                hint = firstMatch(#"(?:run|use):?\s*([A-Za-z0-9_.-]+)"#, in: msg) ?? clean(msg, 80)
            case "idle_prompt":
                phase = .awaitingInput
            default:
                return // transient — leave the existing state alone
            }
        } else if msg.range(of: #"permission|approve|\ballow\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            phase = .awaitingPermission
            hint = firstMatch(#"(?:run|use)(?: the)?:?\s*([A-Za-z0-9_.-]+)"#, in: msg) ?? clean(msg, 80)
        } else {
            phase = .awaitingInput
        }
    default:
        return
    }
    HookState(phase: phase, hint: hint, updatedAtMs: nowMillis()).write(sessionID: sid)
}

func runStatusLine() {
    guard let v = try? JSONSerialization.jsonObject(with: readStdin()) as? [String: Any],
          let path = v["transcript_path"] as? String else { return }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
          let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else { return }
    var acc = TranscriptAccumulator()
    _ = acc.advance(path: path, size: size.uint64Value)
    guard acc.costUSD > 0 else { return }
    FileHandle.standardOutput.write(Data("· ~\(Cost.formatUSD(acc.costUSD))".utf8))
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "hook":
    runHook(role: args.count > 2 ? args[2] : "")
case "statusline":
    runStatusLine()
case "--version":
    print("rune-helper 1")
default:
    FileHandle.standardError.write(Data("usage: rune-helper hook <prompt|stop|notify> | statusline\n".utf8))
}
exit(0)
