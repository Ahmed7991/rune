import Foundation

struct SessionMeta: Identifiable, Equatable, Hashable {
    var id: String
    var projectPath: String
    var title: String
    var modified: Date
    var promptCount: Int
    var costUSD: Double
    var model: String
    var contextTokens: Int
}

struct ProjectStats: Equatable {
    var sessionCount: Int
    var totalCost: Double
    var branch: String?
    var lastActive: Date?
}

struct DiscoveredProject: Equatable {
    var path: String
    var latest: Date
}

/// Everything the UI shows, computed off the main thread in one pass.
struct Snapshot: Equatable {
    var live: [LiveSession] = []
    var queue: [QueueEntry] = []
    var recentRail: [String] = []
    var stats: [String: ProjectStats] = [:]
    var recents: [SessionMeta] = []
    var projectSessions: [String: [SessionMeta]] = [:]
    var computedAt = Date.distantPast

    var waiting: Int { queue.filter { $0.need.isWaiting }.count }
    var working: Int { queue.filter { $0.need == .working }.count }
    var blocked: Int { queue.filter { $0.need == .blocked }.count }

    static func == (a: Snapshot, b: Snapshot) -> Bool {
        a.live == b.live && a.queue == b.queue && a.recentRail == b.recentRail && a.stats == b.stats
            && a.recents == b.recents && a.projectSessions == b.projectSessions
    }
}

/// Reads `~/.claude` and keeps per-transcript accumulators so each refresh only
/// parses bytes appended since the last one. Use from one serial queue.
final class DataEngine: @unchecked Sendable {
    static let maxSessionsPerProject = 60
    static let recentRailWindow: TimeInterval = 14 * 86_400
    static let recentRailMax = 8

    private struct CacheEntry { var inode: UInt64; var acc: TranscriptAccumulator }
    private var cache: [String: CacheEntry] = [:]
    private var dirCwd: [String: String] = [:]

    // Git branches are read on their own queue: projects often live in
    // ~/Documents or ~/Desktop, where the first read waits on a macOS privacy
    // prompt. The dashboard must never block on that.
    private var branchCache: [String: String] = [:]
    private var branchKnown = Set<String>()
    private let gitQueue = DispatchQueue(label: "rune.git", qos: .utility)
    private var gitInFlight = false
    var onBranchesChanged: (() -> Void)?

    private func branch(_ p: String) -> String? { branchCache[p] }

    /// Called on the engine queue.
    private func refreshBranches(_ projects: [String], on engineQueue: DispatchQueue) {
        guard !gitInFlight else { return }
        gitInFlight = true
        gitQueue.async { [weak self] in
            var found: [String: String] = [:]
            for p in projects { if let b = Git.currentBranch(p) { found[p] = b } }
            engineQueue.async {
                guard let self else { return }
                self.gitInFlight = false
                let changed = projects.contains { found[$0] != self.branchCache[$0] || !self.branchKnown.contains($0) }
                for p in projects { self.branchCache[p] = found[p]; self.branchKnown.insert(p) }
                if changed { self.onBranchesChanged?() }
            }
        }
    }

    struct Candidate { var url: URL; var id: String; var modified: Date; var size: UInt64; var inode: UInt64 }

    func candidates(in dir: URL) -> [Candidate] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [Candidate] = []
        for name in names where name.hasSuffix(".jsonl") {
            let id = String(name.dropLast(6))
            guard isValidSessionID(id) else { continue }
            var st = stat()
            let url = dir.appendingPathComponent(name)
            guard stat(url.path, &st) == 0 else { continue }
            let mod = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
            out.append(Candidate(url: url, id: id, modified: mod, size: UInt64(st.st_size), inode: UInt64(st.st_ino)))
        }
        return out
    }

    func accumulator(for c: Candidate) -> TranscriptAccumulator {
        var entry = cache[c.url.path]
        if entry == nil || entry!.inode != c.inode { entry = CacheEntry(inode: c.inode, acc: TranscriptAccumulator()) }
        if !entry!.acc.advance(path: c.url.path, size: c.size) {
            entry = CacheEntry(inode: c.inode, acc: TranscriptAccumulator())
            _ = entry!.acc.advance(path: c.url.path, size: c.size)
        }
        cache[c.url.path] = entry
        return entry!.acc
    }

    func meta(_ c: Candidate, project: String) -> SessionMeta {
        let acc = accumulator(for: c)
        return SessionMeta(id: c.id, projectPath: project, title: acc.title ?? shortSessionLabel(c.id),
                           modified: c.modified, promptCount: acc.promptCount, costUSD: acc.costUSD,
                           model: acc.lastModel, contextTokens: acc.lastContext)
    }

    func sessionMeta(project: String, id: String) -> SessionMeta? {
        let url = Paths.transcript(project: project, session: id)
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        let c = Candidate(url: url, id: id,
                          modified: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)),
                          size: UInt64(st.st_size), inode: UInt64(st.st_ino))
        return meta(c, project: project)
    }

    func listSessions(project: String, limit: Int = DataEngine.maxSessionsPerProject) -> [SessionMeta] {
        candidates(in: Paths.transcriptDir(for: project))
            .sorted { $0.modified > $1.modified }
            .prefix(limit)
            .map { meta($0, project: project) }
    }

    /// Projects with Claude history, newest first. The real path is recovered
    /// from a transcript's `cwd` (the dir name encoding is lossy).
    func discoverProjects() -> [DiscoveredProject] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: Paths.projectsRoot.path) else { return [] }
        var out: [DiscoveredProject] = []
        for d in dirs {
            let dir = Paths.projectsRoot.appendingPathComponent(d, isDirectory: true)
            let files = candidates(in: dir).sorted { $0.modified > $1.modified }
            guard let newest = files.first else { continue }
            var cwd = dirCwd[d]
            if cwd == nil {
                for f in files.prefix(5) {
                    if let c = Self.recoverCwd(f.url) { cwd = c; break }
                }
                if let cwd { dirCwd[d] = cwd }
            }
            guard let path = cwd else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            out.append(DiscoveredProject(path: path, latest: newest.modified))
        }
        return out.sorted { $0.latest > $1.latest }
    }

    static func recoverCwd(_ url: URL) -> String? {
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 512 * 1024) else { return nil }
        for (n, line) in data.split(separator: 0x0A).enumerated() where n < 400 {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               let c = obj["cwd"] as? String, !c.isEmpty { return c }
        }
        return nil
    }

    func snapshot(pinned: [String], detailProjects: [String], queue engineQueue: DispatchQueue) -> Snapshot {
        var snap = Snapshot()
        snap.computedAt = Date()
        let now = nowMillis()

        // Live sessions + the needs-you queue.
        snap.live = LiveSessions.read().filter { isValidSessionID($0.sessionID) }
        snap.queue = snap.live.map { ls in
            let m = sessionMeta(project: ls.cwd, id: ls.sessionID)
            let (need, hint) = Classifier.classify(status: ls.status, updatedAt: ls.updatedAt, now: now,
                                                   hook: HookState.read(sessionID: ls.sessionID))
            return QueueEntry(sessionID: ls.sessionID, projectPath: ls.cwd,
                              title: ls.name ?? m?.title ?? shortSessionLabel(ls.sessionID),
                              need: need, updatedAt: ls.updatedAt,
                              activeAt: need == .working ? max(ls.updatedAt, m.map { Int64($0.modified.timeIntervalSince1970 * 1000) } ?? 0) : ls.updatedAt,
                              costUSD: m?.costUSD ?? 0, hint: hint,
                              model: m?.model ?? "", entrypoint: ls.entrypoint)
        }.sorted { ($0.need, -$0.updatedAt) < ($1.need, -$1.updatedAt) }

        // The rail's auto-discovered "Recent" section.
        let pinnedSet = Set(pinned.map(normalizeProjectPath))
        let home = normalizeProjectPath(Paths.home.path)
        let cutoff = Date().addingTimeInterval(-Self.recentRailWindow)
        snap.recentRail = discoverProjects()
            .map { normalizeProjectPath($0.path) == $0.path ? $0 : DiscoveredProject(path: normalizeProjectPath($0.path), latest: $0.latest) }
            .filter { !pinnedSet.contains($0.path) && $0.path != home && !$0.path.hasPrefix("/tmp") && !$0.path.hasPrefix("/private/") && $0.latest >= cutoff }
            .prefix(Self.recentRailMax).map(\.path)

        // Per-project stats + recent sessions across every project on the rail.
        let rail = pinned + snap.recentRail
        var all: [SessionMeta] = []
        for p in rail {
            let files = candidates(in: Paths.transcriptDir(for: p)).sorted { $0.modified > $1.modified }
            var total = 0.0
            var metas: [SessionMeta] = []
            for f in files {
                let m = meta(f, project: p)
                total += m.costUSD
                metas.append(m)
            }
            snap.stats[p] = ProjectStats(sessionCount: files.count, totalCost: total,
                                         branch: branch(p), lastActive: files.first?.modified)
            all.append(contentsOf: metas.prefix(30))
            if detailProjects.contains(p) { snap.projectSessions[p] = Array(metas.prefix(Self.maxSessionsPerProject)) }
        }
        for p in detailProjects where snap.projectSessions[p] == nil {
            snap.projectSessions[p] = listSessions(project: p)
            if snap.stats[p] == nil {
                let list = snap.projectSessions[p] ?? []
                snap.stats[p] = ProjectStats(sessionCount: list.count, totalCost: list.reduce(0) { $0 + $1.costUSD },
                                             branch: branch(p), lastActive: list.first?.modified)
            }
        }
        snap.recents = Array(all.sorted { $0.modified > $1.modified }.prefix(30))
        refreshBranches(Array(Set(rail + detailProjects)), on: engineQueue)
        return snap
    }
}
