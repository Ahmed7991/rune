import Foundation

/// Where Claude Code keeps its state, and rune's own files inside it.
/// Read-only for everything under `~/.claude` except rune's opt-in installers.
enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static var claudeDir: URL { home.appendingPathComponent(".claude", isDirectory: true) }
    static var sessionsDir: URL { claudeDir.appendingPathComponent("sessions", isDirectory: true) }
    static var projectsRoot: URL { claudeDir.appendingPathComponent("projects", isDirectory: true) }
    static var settingsFile: URL { claudeDir.appendingPathComponent("settings.json") }

    /// rune's per-session hook state (written by `rune-helper hook …`).
    static var stateDir: URL { claudeDir.appendingPathComponent("rune-state", isDirectory: true) }
    /// Where the installer copies `rune-helper`, so moving Rune.app never breaks hooks.
    static var hooksDir: URL { claudeDir.appendingPathComponent("rune-hooks", isDirectory: true) }
    static var installedHelper: URL { hooksDir.appendingPathComponent("rune-helper") }

    /// Claude encodes a session's cwd into its transcript directory name by
    /// replacing every non-`[A-Za-z0-9]` character with `-` (lossy, forward only).
    static func encodeCwd(_ path: String) -> String {
        String(path.unicodeScalars.map { s -> Character in
            (s.isASCII && (CharacterSet.alphanumerics.contains(s))) ? Character(s) : "-"
        })
    }

    static func transcriptDir(for project: String) -> URL {
        projectsRoot.appendingPathComponent(encodeCwd(project), isDirectory: true)
    }

    static func transcript(project: String, session: String) -> URL {
        transcriptDir(for: project).appendingPathComponent("\(session).jsonl")
    }

    static func transcriptExists(project: String, session: String) -> Bool {
        FileManager.default.fileExists(atPath: transcript(project: project, session: session).path)
    }
}

/// Canonical `8-4-4-4-12` hex UUID check: the trust boundary before any id
/// reaches `claude --resume` or becomes part of a file name.
func isValidSessionID(_ s: String) -> Bool {
    let b = Array(s.utf8)
    guard b.count == 36 else { return false }
    for (i, c) in b.enumerated() {
        switch i {
        case 8, 13, 18, 23:
            if c != UInt8(ascii: "-") { return false }
        default:
            let hex = (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
            if !hex { return false }
        }
    }
    return true
}

/// Strip a trailing `/` so `/x/p` and `/x/p/` are one project.
func normalizeProjectPath(_ path: String) -> String {
    var p = path
    while p.hasSuffix("/") { p.removeLast() }
    return p.isEmpty ? "/" : p
}

func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// Write `data` atomically and owner-only (0600) through an O_EXCL temp file,
/// so a crash can't truncate the target and a planted symlink can't hijack it.
func writePrivateAtomically(_ data: Data, to url: URL) throws {
    let tmp = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).rune-tmp.\(getpid()).\(UInt64(Date().timeIntervalSince1970 * 1e9))")
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var ok = true
    data.withUnsafeBytes { buf in
        var off = 0
        while off < buf.count {
            let n = write(fd, buf.baseAddress!.advanced(by: off), buf.count - off)
            if n <= 0 { ok = false; break }
            off += n
        }
    }
    close(fd)
    guard ok else {
        unlink(tmp.path)
        throw POSIXError(.EIO)
    }
    if rename(tmp.path, url.path) != 0 {
        let err = errno
        unlink(tmp.path)
        throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
    }
}

/// Single-quote a string for a shell command, escaping embedded quotes.
func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
