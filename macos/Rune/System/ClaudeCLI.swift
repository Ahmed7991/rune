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

    /// Installs Claude Code the way https://claude.ai/install.sh does
    /// (latest version → manifest → download → SHA-256 check →
    /// `claude install`), with a download that survives a flaky connection.
    /// The official script fetches ~340 MB in one silent `curl` and throws the
    /// file away if the connection drops, so on a slow or unstable network it
    /// can never finish. Here the binary is downloaded to a `.part` file that
    /// is resumed (`curl -C -`) after a stall or drop, kept between attempts,
    /// and only used once its checksum matches the release manifest. It runs
    /// under /bin/bash whatever the user's login shell is.
    static let installScript = #"""
    /bin/bash -s <<'RUNE_INSTALL'
    set -u
    base=https://downloads.claude.ai/claude-code-releases
    dir="$HOME/.claude/downloads"
    watch=""
    stop_progress() {
      if [ -n "$watch" ]; then kill "$watch" 2>/dev/null; wait "$watch" 2>/dev/null; watch=""; fi
    }
    trap stop_progress EXIT
    fail() {
      stop_progress
      printf '\n\n\033[1;31m✗ %s\033[0m\n' "$1"
      printf '%s\n' "${2:-Check your connection, then press ⌘W and click Install again.}"
      exit 1
    }
    get() { curl -fsSL --connect-timeout 20 --max-time 60 --retry 3 --retry-delay 2 "$1" 2>/dev/null; }

    printf '\033[1mInstalling Claude Code\033[0m\n'
    printf 'From Anthropic’s release server (downloads.claude.ai), the same steps as\n'
    printf 'claude.ai/install.sh, with a download that resumes if the connection drops.\n\n'

    case "$(uname -m)" in
      arm64) plat=darwin-arm64 ;;
      *) plat=darwin-x64; [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ] && plat=darwin-arm64 ;;
    esac
    ver=$(get "$base/latest")
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || fail "Couldn’t reach downloads.claude.ai."
    entry=$(get "$base/$ver/manifest.json" | tr -d '\n\r\t ' | grep -o "\"$plat\":{[^{}]*")
    sum=$(printf '%s' "$entry" | grep -o '"checksum":"[a-f0-9]\{64\}"' | grep -o '[a-f0-9]\{64\}')
    size=$(printf '%s' "$entry" | grep -o '"size":[0-9]*' | grep -o '[0-9]*$')
    [ -n "$sum" ] && [ -n "$size" ] || fail "Couldn’t read the release manifest for $plat."

    mkdir -p "$dir"
    bin="$dir/claude-$ver-$plat"
    part="$bin.part"
    for f in "$dir"/claude-*.part; do [ "$f" != "$part" ] && rm -f "$f"; done
    have() { if [ -f "$part" ]; then stat -f%z "$part"; else echo 0; fi; }
    total_mb=$((size / 1048576))
    printf 'Version %s for %s · %d MB\n\n' "$ver" "$plat" "$total_mb"
    [ "$(have)" -gt 0 ] && printf 'Resuming the earlier download.\n'

    (
      last=-1; still=0
      while :; do
        s=$(have)
        if [ "$s" = "$last" ]; then still=$((still + 1)); else still=0; fi
        last=$s
        if [ $still -ge 8 ]; then
          printf '\r  %d of %d MB (%d%%) · connection stalled, reconnecting…        ' $((s / 1048576)) "$total_mb" $((s * 100 / size))
        else
          printf '\r  Downloading… %d of %d MB (%d%%)                              ' $((s / 1048576)) "$total_mb" $((s * 100 / size))
        fi
        sleep 1
      done
    ) &
    watch=$!

    misses=0
    while [ "$(have)" -lt "$size" ]; do
      before=$(have)
      curl -fsSL -C - --connect-timeout 20 --speed-limit 1024 --speed-time 20 \
        -o "$part" "$base/$ver/$plat/claude" 2>/dev/null
      code=$?
      if [ "$(have)" -gt "$before" ]; then misses=0; else misses=$((misses + 1)); fi
      [ $misses -ge 6 ] && fail "The download keeps failing (curl exit $code)." \
        "The part already downloaded is kept: press ⌘W and click Install again to resume."
      [ "$(have)" -lt "$size" ] && sleep 2
    done
    stop_progress
    printf '\r  Downloaded %d MB.                                                \n' "$total_mb"

    printf 'Verifying checksum… '
    if [ "$(shasum -a 256 "$part" | cut -d' ' -f1)" != "$sum" ]; then
      rm -f "$part"
      fail "The download was corrupted (checksum mismatch)." "Press ⌘W and click Install again to download it fresh."
    fi
    printf 'OK\n\nSetting up Claude Code…\n'
    mv -f "$part" "$bin" && chmod +x "$bin" || fail "Couldn’t prepare the downloaded file."
    (cd "$dir" && exec "$bin" install) </dev/null
    code=$?
    rm -f "$bin"
    [ $code = 0 ] || fail "Setup stopped (exit $code)." "Press ⌘W and click Install again."
    printf '\n\033[1;32m✓ Claude Code is installed.\033[0m rune picks it up automatically — close this tab with ⌘W and start a session.\n'
    RUNE_INSTALL
    """#
}
