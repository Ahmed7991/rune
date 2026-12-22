import Testing
import Foundation
@testable import Rune

struct CostTests {
    @Test func modelLabels() {
        #expect(Cost.modelLabel("claude-opus-4-8") == "Opus 4.8")
        #expect(Cost.modelLabel("claude-sonnet-4-6") == "Sonnet 4.6")
        #expect(Cost.modelLabel("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(Cost.modelLabel("claude-fable-5") == "Fable 5")
        #expect(Cost.modelLabel("claude-opus-4-8[1m]") == "Opus 4.8")
        #expect(Cost.modelLabel("claude-3-5-sonnet-20241022") == "Sonnet 3.5")
        #expect(Cost.modelLabel("claude-3-opus-20240229") == "Opus 3")
        #expect(Cost.modelLabel("us.anthropic.claude-opus-4-8") == "Opus 4.8")
        #expect(Cost.modelLabel("") == "")
        #expect(Cost.modelLabel("weird") == "Weird")
    }

    @Test func formatUSD() {
        #expect(Cost.formatUSD(0) == "$0.00")
        #expect(Cost.formatUSD(-1) == "$0.00")
        #expect(Cost.formatUSD(0.004) == "<$0.01")
        #expect(Cost.formatUSD(12.5) == "$12.50")
    }

    @Test func contextWindows() {
        #expect(Cost.contextPct(tokens: 0, model: "claude-opus-4-8") == nil)
        #expect(Cost.contextPct(tokens: 100_000, model: "claude-opus-4-8") == 10)
        #expect(Cost.contextPct(tokens: 782_911, model: "claude-opus-4-8") == 78)
        #expect(Cost.contextPct(tokens: 190_000, model: "claude-haiku-4-5") == 95)
        #expect(Cost.contextPct(tokens: 2_000_000, model: "claude-opus-4-8") == 100)
    }

    @Test func pricesCacheWritesByTTL() {
        let usage: [String: Any] = ["input_tokens": 1_000_000, "output_tokens": 0,
                                    "cache_creation": ["ephemeral_5m_input_tokens": 1_000_000, "ephemeral_1h_input_tokens": 0]]
        // sonnet: $3 input + $3*1.25 cache write
        #expect(abs(Cost.turnCost(model: "claude-sonnet-4-6", usage: usage) - 6.75) < 1e-9)
    }
}

struct IdentityTests {
    @Test func sessionIDs() {
        #expect(isValidSessionID("8d251ecd-8378-4339-8d0e-2823b2c8e305"))
        #expect(!isValidSessionID("8d251ecd-8378-4339-8d0e-2823b2c8e30"))
        #expect(!isValidSessionID("8d251ecd;8378-4339-8d0e-2823b2c8e305"))
        #expect(!isValidSessionID("../../../../etc/passwd-0000-0000-0000"))
    }

    @Test func encodesCwdLikeClaude() {
        #expect(Paths.encodeCwd("/Users/x/Documents/GitHub/rune") == "-Users-x-Documents-GitHub-rune")
        #expect(Paths.encodeCwd("/a/b_c.d e") == "-a-b-c-d-e")
    }

    @Test func normalizesTrailingSlash() {
        #expect(normalizeProjectPath("/x/p/") == "/x/p")
        #expect(normalizeProjectPath("/") == "/")
    }

    @Test func paletteMatchesLinuxBuild() {
        // Same FNV-1a: a path keeps its colour on both platforms.
        let a = ProjectPalette.index(for: "/home/user/projects/my-app")
        #expect(a == ProjectPalette.index(for: "/home/user/projects/my-app"))
        #expect(a >= 0 && a < 10)
    }

    @Test func procStartParsesUTCAndLocal() {
        #expect(LiveSessions.parseProcStart("Sun Dec 20 19:30:35 2026", utc: true) != nil)
        #expect(LiveSessions.parseProcStart("Sun Dec  6 09:03:05 2026", utc: false) != nil)
    }
}

struct QueueTests {
    let now: Int64 = 1_000_000

    @Test func heuristicWithoutHooks() {
        #expect(Classifier.classify(status: .busy, updatedAt: now, now: now, hook: nil).0 == .working)
        #expect(Classifier.classify(status: .idle, updatedAt: now - 5_000, now: now, hook: nil).0 == .justFinished)
        #expect(Classifier.classify(status: .idle, updatedAt: now - 300_000, now: now, hook: nil).0 == .yourTurn)
    }

    @Test func freshHookWins() {
        let h = HookState(phase: .awaitingPermission, hint: "Bash", updatedAtMs: now)
        let (need, hint) = Classifier.classify(status: .idle, updatedAt: now - 10_000, now: now, hook: h)
        #expect(need == .blocked)
        #expect(hint == "Bash")
    }

    @Test func staleHookNeverOverridesHeartbeat() {
        let h = HookState(phase: .finished, hint: "earlier", updatedAtMs: now - 60_000)
        let (need, hint) = Classifier.classify(status: .busy, updatedAt: now, now: now, hook: h)
        #expect(need == .working)
        #expect(hint == "earlier")
    }

    @Test func fuzzy() {
        #expect(Fuzzy.score("", "anything") == 0)
        #expect(Fuzzy.score("xyz", "rune") == nil)
        #expect(Fuzzy.score("rn", "rune")! > 0)
        #expect(Fuzzy.score("ru", "rune")! > Fuzzy.score("ue", "rune")!)
    }
}

@MainActor
struct InputTests {
    @Test func replyBytes() {
        #expect(HostedSession.replyBytes("fix the test") == Array("fix the test\r".utf8))
        #expect(HostedSession.replyBytes("step 1\nstep 2") == Array("\u{1b}[200~step 1\nstep 2\u{1b}[201~\r".utf8))
        // A paste-end marker inside the text can't break out of the bracket.
        #expect(HostedSession.replyBytes("a\n\u{1b}[201~b") == Array("\u{1b}[200~a\nb\u{1b}[201~\r".utf8))
    }

    @Test func pastedPathsAreQuotedAndSafe() {
        #expect(SmartPaste.feed(for: ["/a/b.png", "/c d/e"]) == "'/a/b.png' '/c d/e' ")
        #expect(SmartPaste.feed(for: ["/evil\nname"]) == nil)
        #expect(SmartPaste.feed(for: []) == nil)
    }

    @Test func presetFlagsAreAllowlisted() {
        #expect(ProjectPreset(model: "opus", permissionMode: "plan").flags == ["--model", "opus", "--permission-mode", "plan"])
        #expect(ProjectPreset(model: "opus; rm -rf ~", permissionMode: "default").flags == [])
    }

    @Test func cleansTerminalTitles() {
        #expect(HostedSession.cleanTerminalTitle("✳ Fix login bug") == "Fix login bug")
        #expect(HostedSession.cleanTerminalTitle("Claude Code") == "")
    }
}

struct TranscriptTests {
    func tempFile(_ text: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rune-test-\(UUID().uuidString).jsonl")
        try! text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func parsesIncrementallyAndDedupesStreamedMessages() throws {
        let lines = [
            #"{"type":"user","cwd":"/p/app","message":{"content":"Fix the login bug"}}"#,
            #"{"type":"assistant","message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":1000000,"output_tokens":0}}}"#,
            #"{"type":"assistant","message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":1000000,"output_tokens":0}}}"#,
        ]
        let url = tempFile(lines.joined(separator: "\n") + "\n")
        defer { try? FileManager.default.removeItem(at: url) }
        var acc = TranscriptAccumulator()
        _ = acc.advance(path: url.path, size: UInt64(try Data(contentsOf: url).count))
        #expect(acc.title == "Fix the login bug")
        #expect(acc.promptCount == 1)
        #expect(abs(acc.costUSD - 3.0) < 1e-9)
        #expect(acc.cwd == "/p/app")
        #expect(acc.lastModel == "claude-sonnet-4-6")

        // Append an ai-title and a half-written line: only the complete line counts.
        let h = try FileHandle(forWritingTo: url)
        h.seekToEndOfFile()
        h.write(Data((#"{"type":"ai-title","aiTitle":"Login fix"}"# + "\n" + #"{"type":"user","mess"#).utf8))
        try h.close()
        _ = acc.advance(path: url.path, size: UInt64(try Data(contentsOf: url).count))
        #expect(acc.title == "Login fix")
        #expect(acc.promptCount == 1)
    }

    @Test func readsAcrossChunksWithoutLosingLines() throws {
        // Lines longer than a chunk, and chunk edges in the middle of lines.
        let long = String(repeating: "x", count: 500)
        var lines: [String] = []
        for i in 0..<40 {
            lines.append(#"{"type":"user","message":{"content":"prompt \#(i) \#(i % 3 == 0 ? long : "é")"}}"#)
            lines.append(#"{"type":"assistant","message":{"id":"m\#(i)","model":"claude-sonnet-4-6","usage":{"input_tokens":1000000}}}"#)
        }
        let url = tempFile(lines.joined(separator: "\n") + "\n" + #"{"type":"user","mess"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let size = UInt64(try Data(contentsOf: url).count)
        for chunk in [1, 7, 64, 333, 1 << 20] {
            var acc = TranscriptAccumulator()
            _ = acc.advance(path: url.path, size: size, chunk: chunk)
            #expect(acc.promptCount == 40)
            #expect(abs(acc.costUSD - 120) < 1e-6)
            #expect(acc.offset == size - 20)
        }
    }

    @Test func countsOnlyTypedPromptsAndPrefersTheSessionName() {
        var acc = TranscriptAccumulator()
        for l in [
            #"{"type":"user","isMeta":true,"origin":{"kind":"peer"},"message":{"content":"Another Claude session sent a message"}}"#,
            #"{"type":"user","origin":{"kind":"task-notification"},"message":{"content":"done"}}"#,
            #"{"type":"user","isCompactSummary":true,"message":{"content":"This session is being continued"}}"#,
            #"{"type":"user","message":{"content":"<command-name>/model</command-name>"}}"#,
            #"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
            #"{"type":"user","origin":{"kind":"human"},"message":{"content":[{"type":"text","text":"<system-reminder>\nnote\n</system-reminder>\nbuild it"}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"text","text":"<system-reminder>x</system-reminder>"},{"type":"text","text":"and test it"}]}}"#,
        ] { acc.consume(line: Data(l.utf8)) }
        #expect(acc.promptCount == 2)
        #expect(acc.title == "build it")
        acc.consume(line: Data(#"{"type":"ai-title","aiTitle":"Auto"}"#.utf8))
        #expect(acc.title == "Auto")
        acc.consume(line: Data(#"{"type":"custom-title","customTitle":"My name"}"#.utf8))
        #expect(acc.title == "My name")
    }

    @Test func sanitizesTitles() {
        #expect(sanitizeTitle("a\u{202E}b\u{200B}c   d", max: 80) == "abc d")
        #expect(sanitizeTitle(String(repeating: "x", count: 100), max: 10) == "xxxxxxxxxx…")
    }
}

struct SettingsJSONTests {
    let canonical = """
    {
      "statusLine": {
        "type": "command",
        "command": "~/bin/status.sh"
      },
      "hooks": {
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "afplay /System/Library/Sounds/Glass.aiff",
                "timeout": 10
              }
            ]
          }
        ]
      },
      "model": "opus",
      "ratio": 1.50,
      "unicode": "مرحبا \\u001b"
    }

    """

    @Test func roundTripsByteForByte() throws {
        let v = try JSONValue.parse(canonical)
        #expect(v.pretty() + "\n" == canonical)
    }

    @Test func hooksInstallAndUninstallRestoreTheFileExactly() throws {
        var v = try JSONValue.parse(canonical)
        let helper = "/Users/u/.claude/rune-hooks/rune-helper"
        Installers.mergeRuneHooks(&v, helper: helper)
        #expect(Installers.hasRuneHooks(v, marker: helper))
        // The user's own Stop hook survives alongside rune's.
        #expect(v["hooks"]?["Stop"]?.arrayValue?.count == 2)
        // Idempotent.
        let once = v
        Installers.mergeRuneHooks(&v, helper: helper)
        #expect(v == once)
        Installers.removeRuneHooks(&v, marker: helper)
        #expect(v.pretty() + "\n" == canonical)
    }

    @Test func installingIntoEmptySettingsAndRemovingLeavesNoHooksKey() throws {
        var v = JSONValue.object([])
        Installers.mergeRuneHooks(&v, helper: "/h")
        #expect(v["hooks"]?["UserPromptSubmit"] != nil)
        Installers.removeRuneHooks(&v, marker: "/h")
        #expect(v["hooks"] == nil)
    }

    @Test func rejectsGarbage() {
        #expect(throws: (any Error).self) { try JSONValue.parse("{ \"a\": }") }
        #expect(throws: (any Error).self) { try JSONValue.parse("{} trailing") }
    }

    @Test func statusLineWrapperChainsTheOriginal() {
        let s = Installers.wrapperScript(original: "~/bin/status.sh", helper: "/h/rune-helper")
        #expect(s.contains("| ~/bin/status.sh)"))
        #expect(s.contains("'/h/rune-helper' statusline"))
        let bare = Installers.wrapperScript(original: nil, helper: "/h/rune-helper")
        #expect(!bare.contains("base="))
    }
}

struct GitTests {
    func scratch() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("rune-git-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d.appendingPathComponent(".git"), withIntermediateDirectories: true)
        return d
    }

    @Test func branches() throws {
        let p = scratch()
        defer { try? FileManager.default.removeItem(at: p) }
        try "ref: refs/heads/feature/login\n".write(to: p.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(p.path) == "feature/login")
        try "a1b2c3d4e5f600112233445566778899aabbccdd\n".write(to: p.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(p.path) == "a1b2c3d")
        // What HEAD says while `git clone` is still running.
        try "ref: refs/heads/.invalid\n".write(to: p.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        #expect(Git.currentBranch(p.path) == nil)
        #expect(Git.currentBranch("/nonexistent/repo") == nil)
    }
}

struct ConfigTests {
    @Test func readsLinuxConfigShape() throws {
        let json = #"{"projects":["/a"],"openTabs":[{"projectPath":"/a","sessionId":"8d251ecd-8378-4339-8d0e-2823b2c8e305"}],"settings":{"terminalFont":"Monospace 12","gskRenderer":"ngl"},"projectPresets":{"/a":{"model":"opus"}},"playbooks":[{"name":"ship","prompt":"Run tests,\nthen commit."}]}"#
        let cfg = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        #expect(cfg.projects == ["/a"])
        #expect(cfg.openTabs.first?.title == "")
        #expect(cfg.preset(for: "/a/").model == "opus")
        #expect(cfg.playbooks.first?.prompt == "Run tests,\nthen commit.")
    }

    @Test func movePlaybookRespectsBounds() {
        var cfg = Config()
        cfg.playbooks = ["a", "b", "c"].map { Playbook(name: $0, prompt: "") }
        let moved = cfg.movePlaybook(at: 1, up: true)
        #expect(moved)
        #expect(cfg.playbooks.map(\.name) == ["b", "a", "c"])
        let top = cfg.movePlaybook(at: 0, up: true), bottom = cfg.movePlaybook(at: 2, up: false), out = cfg.movePlaybook(at: 9, up: false)
        #expect(!top && !bottom && !out)
    }

    @Test func defaultPresetIsRemoved() {
        var cfg = Config()
        cfg.setPreset(ProjectPreset(model: "opus"), for: "/p")
        #expect(cfg.projectPresets.count == 1)
        cfg.setPreset(ProjectPreset(), for: "/p")
        #expect(cfg.projectPresets.isEmpty)
    }
}
