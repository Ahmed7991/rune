import Foundation
import Darwin

enum RunStatus: Equatable { case busy, idle }

/// One live `claude` process, joined from `~/.claude/sessions/<pid>.json`.
struct LiveSession: Equatable {
    var sessionID: String
    var pid: Int32
    var cwd: String
    var status: RunStatus
    var updatedAt: Int64
    /// A user-set session name (Claude desktop writes this), if any.
    var name: String?
    /// Where the session was started from (e.g. "claude-desktop", "cli").
    var entrypoint: String?
}

enum LiveSessions {
    /// Every live interactive Claude session on this Mac, one per session id
    /// (freshest heartbeat wins). Stale files for exited pids are ignored.
    static func read() -> [LiveSession] {
        let dir = Paths.sessionsDir
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var best: [String: LiveSession] = [:]
        for name in names where name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let kind = v["kind"] as? String, kind != "interactive" { continue }
            let pid = (v["pid"] as? NSNumber)?.int32Value ?? 0
            guard pid > 0, isAlive(pid: pid, procStart: v["procStart"] as? String) else { continue }
            guard let sid = v["sessionId"] as? String else { continue }
            let status: RunStatus = (v["status"] as? String) == "busy" ? .busy : .idle
            let updated = (v["statusUpdatedAt"] as? NSNumber)?.int64Value ?? 0
            let cwd = (v["cwd"] as? String) ?? processCwd(pid: pid) ?? ""
            let rawName = (v["name"] as? String).map { sanitizeTitle($0, max: 80) }
            let session = LiveSession(sessionID: sid, pid: pid, cwd: cwd, status: status, updatedAt: updated,
                                      name: (rawName?.isEmpty ?? true) ? nil : rawName,
                                      entrypoint: v["entrypoint"] as? String)
            if let cur = best[sid], cur.updatedAt >= updated { continue }
            best[sid] = session
        }
        return Array(best.values)
    }

    /// macOS has no /proc: ask the kernel. `kill(pid, 0)` says the pid exists;
    /// the recorded start time (when present) guards against pid reuse.
    static func isAlive(pid: Int32, procStart: String?) -> Bool {
        if kill(pid, 0) != 0 && errno != EPERM { return false }
        guard let procStart, let actual = startTime(pid: pid) else { return true }
        // Claude writes this ctime-style string in UTC on some versions and in
        // local time on others; accept either.
        let candidates = [parseProcStart(procStart, utc: true), parseProcStart(procStart, utc: false)].compactMap { $0 }
        if candidates.isEmpty { return true }
        return candidates.contains { abs($0.timeIntervalSince(actual)) < 3 }
    }

    static func startTime(pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    private static func formatter(utc: Bool) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        if utc { f.timeZone = TimeZone(identifier: "UTC") }
        return f
    }
    private static let utcFormatter = formatter(utc: true)
    private static let localFormatter = formatter(utc: false)

    /// `procStart` is a ctime-style string, e.g. "Sun Dec 20 19:30:35 2026".
    static func parseProcStart(_ s: String, utc: Bool) -> Date? {
        let collapsed = s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return (utc ? utcFormatter : localFormatter).date(from: collapsed)
    }

    /// Fallback for older Claude versions that don't record `cwd`.
    static func processCwd(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }
}
