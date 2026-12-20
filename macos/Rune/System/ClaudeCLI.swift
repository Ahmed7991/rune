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
}
