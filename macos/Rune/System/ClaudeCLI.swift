import Foundation

/// Finds the `claude` CLI and the user's login environment.
///
/// Apps launched from Finder get a minimal environment (no shell PATH, no LANG),
/// so rune asks the user's login shell once for its PATH and uses that for every
/// session — the same PATH `claude` would see in Terminal.
enum ClaudeCLI {
    static var userShell: String {
        let sh = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        if !sh.isEmpty, FileManager.default.isExecutableFile(atPath: sh) { return sh }
        if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell { return String(cString: s) }
        return "/bin/zsh"
    }

    /// A POSIX-compatible shell to run rune's launch script with. fish/nu etc.
    /// don't speak `"$@"`, so fall back to zsh for those.
    static var scriptShell: String {
        let name = (userShell as NSString).lastPathComponent
        return ["zsh", "bash", "sh", "ksh", "dash"].contains(name) ? userShell : "/bin/zsh"
    }

    private static var cachedPath: String?
    private static var cachedLoginPATH: String?

    /// PATH from a login shell (cached). Falls back to a sensible default.
    static func loginPATH() -> String {
        if let p = cachedLoginPATH { return p }
        let out = run(scriptShell, ["-l", "-c", "printf '%s' \"$PATH\""], timeout: 4)
        let fallback = "\(Paths.home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let path = (out?.isEmpty == false) ? out! : fallback
        cachedLoginPATH = path
        return path
    }

    /// Absolute path of `claude`, or nil if it isn't installed.
    static func locate(refresh: Bool = false) -> String? {
        if let dev = ProcessInfo.processInfo.environment["RUNE_CLAUDE_PATH"], FileManager.default.isExecutableFile(atPath: dev) { return dev }
        if !refresh, let p = cachedPath, FileManager.default.isExecutableFile(atPath: p) { return p }
        var dirs = loginPATH().split(separator: ":").map(String.init)
        dirs += ["\(Paths.home.path)/.local/bin", "\(Paths.home.path)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        for d in dirs {
            let p = (d as NSString).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: p) { cachedPath = p; return p }
        }
        cachedPath = nil
        return nil
    }

    /// Environment for a session's PTY: the app env with Claude Code's own
    /// nesting markers scrubbed, plus a login PATH, UTF-8 locale and terminal hints.
    static func sessionEnvironment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k == "CLAUDECODE" || k == "AI_AGENT" || k.hasPrefix("CLAUDE_CODE_") || k.hasPrefix("__CF") || k == "XPC_SERVICE_NAME" || k.hasPrefix("RUNE_") {
            env.removeValue(forKey: k)
        }
        env["PATH"] = loginPATH()
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "rune"
        env["TERM_PROGRAM_VERSION"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        env["CLAUDE_CODE_NO_FLICKER"] = "1"
        env["CLAUDE_CODE_FORCE_SYNC_OUTPUT"] = "1"
        if env["LANG"] == nil || env["LANG"]!.isEmpty { env["LANG"] = "en_US.UTF-8" }
        env["SHELL"] = userShell
        env["HOME"] = Paths.home.path
        return env.map { "\($0.key)=\($0.value)" }
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The official installer command, offered in the onboarding screen.
    static let installCommand = "curl -fsSL https://claude.ai/install.sh | bash"

    /// Runs the official installer with two additions:
    ///  * a temporary CURL_HOME whose .curlrc makes the installer's own curl
    ///    abort a stalled transfer (no progress for 30 s) and retry it, instead
    ///    of hanging forever on a dead connection;
    ///  * a live progress line, since the installer downloads ~340 MB silently.
    static let installScript = #"""
    printf '\033[1mInstalling Claude Code\033[0m\n'
    printf 'Running the official installer: curl -fsSL https://claude.ai/install.sh | bash\n\n'
    base=https://downloads.claude.ai/claude-code-releases
    case "$(uname -m)" in arm64) plat=darwin-arm64 ;; *) plat=darwin-x64 ;; esac
    rune_tmp=$(mktemp -d)
    printf 'speed-limit = 1024\nspeed-time = 30\nconnect-timeout = 20\nretry = 3\nretry-delay = 2\n' > "$rune_tmp/.curlrc"
    export CURL_HOME="$rune_tmp"
    ver=$(curl -fsSL --max-time 20 "$base/latest" 2>/dev/null)
    total=$(curl -fsSL --max-time 20 "$base/$ver/manifest.json" 2>/dev/null | tr -d '\n ' | grep -o "\"$plat\":{[^}]*" | grep -o '"size":[0-9]*' | grep -o '[0-9]*$')
    file="$HOME/.claude/downloads/claude-$ver-$plat"
    (
      last=-1; still=0; seen=0
      while sleep 2; do
        f=""
        for c in "$file" "$file.zst"; do [ -f "$c" ] && f="$c"; done
        if [ -z "$f" ]; then [ $seen = 1 ] && exit 0; continue; fi
        seen=1
        s=$(stat -f%z "$f" 2>/dev/null || echo 0)
        if [ "$s" = "$last" ]; then still=$((still + 2)); else still=0; fi
        last=$s
        mb=$((s / 1048576))
        if [ -n "$total" ] && [ "$f" = "$file" ] && [ "$s" -ge "$total" ]; then
          printf '\r  Downloaded %d MB — verifying and setting up…                    \n' "$mb"; exit 0
        fi
        pct=""
        [ -n "$total" ] && [ "$f" = "$file" ] && pct=" ($((s * 100 / total))%)"
        if [ $still -ge 20 ]; then
          printf '\r  Downloaded %d MB%s — waiting on the network (retries automatically)…   ' "$mb" "$pct"
        else
          printf '\r  Downloading… %d MB%s                                                  ' "$mb" "$pct"
        fi
      done
    ) &
    rune_watch=$!
    curl -fsSL https://claude.ai/install.sh | bash
    rune_status=$?
    kill $rune_watch 2>/dev/null; wait $rune_watch 2>/dev/null
    rm -rf "$rune_tmp"; unset CURL_HOME
    printf '\n'
    if [ $rune_status = 0 ]; then
      printf '\033[1;32m✓ Claude Code is installed.\033[0m rune picks it up automatically — close this tab with ⌘W and start a session.\n'
    else
      printf '\033[1;31m✗ The installer stopped (exit %d).\033[0m Check your connection, then press ⌘W and click Install again.\n' $rune_status
    fi
    """#
}
