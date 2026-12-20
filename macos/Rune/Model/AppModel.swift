import AppKit
import Observation
import UserNotifications

enum Selection: Hashable {
    case home
    case project(String)
    case session(String)
}

/// The single source of truth the whole UI observes.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var config: Config
    var snapshot = Snapshot()
    var sessions: [HostedSession] = []
    var selection: Selection = .home {
        didSet { selectionChanged(from: oldValue) }
    }
    var claudePath: String?
    var replyTarget: ReplyTarget?
    var presetTarget: String?
    var hooksOn = false
    var statusLineOn = false
    var isLoading = true
    /// Bumped to make the visible terminal take keyboard focus.
    var focusToken = 0

    struct ReplyTarget: Identifiable, Equatable { var id: String; var title: String; var projectPath: String }

    @ObservationIgnored private let engine = DataEngine()
    @ObservationIgnored private let engineQueue = DispatchQueue(label: "rune.engine", qos: .userInitiated)
    @ObservationIgnored private var watcher: FileWatcher?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshPending = false
    @ObservationIgnored private var refreshRunning = false
    @ObservationIgnored private var lastNeeds: [String: Need] = [:]
    @ObservationIgnored var onSnapshot: [() -> Void] = []

    private init() {
        config = Config.load()
        sessions = config.openTabs.filter { isValidSessionID($0.sessionId) }.map {
            HostedSession(id: $0.sessionId, projectPath: $0.projectPath, title: $0.title)
        }
        for s in sessions { wire(s) }
    }

    // MARK: Lifecycle

    func start() {
        engine.onBranchesChanged = { DispatchQueue.main.async { self.requestRefresh() } }
        DispatchQueue.global(qos: .utility).async {
            let path = ClaudeCLI.locate()
            SmartPaste.pruneStale()
            Installers.refreshHelperIfNeeded()
            let hooks = Installers.hooksInstalled(), sl = Installers.statusLineInstalled()
            DispatchQueue.main.async {
                self.claudePath = path
                self.hooksOn = hooks
                self.statusLineOn = sl
            }
        }
        try? FileManager.default.createDirectory(at: Paths.sessionsDir, withIntermediateDirectories: true)
        watcher = FileWatcher(paths: [Paths.claudeDir.path]) { [weak self] in self?.requestRefresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        requestRefresh()
    }

    /// Cheap per-tick work: scan hosted screens for permission dialogs and
    /// re-run the (cached, incremental) snapshot so time-based states age.
    private func tick() {
        checkForClaude()
        var changed = false
        for s in sessions where s.isRunning {
            let p = s.scanForPermissionPrompt()
            if p != s.screenPrompt { s.screenPrompt = p; changed = true }
        }
        if changed { applyHostedState() }
        requestRefresh()
    }

    func requestRefresh() {
        if refreshRunning { refreshPending = true; return }
        refreshRunning = true
        let pinned = config.projects
        var detail: [String] = []
        if case .project(let p) = selection { detail.append(p) }
        engineQueue.async { [engine] in
            let snap = engine.snapshot(pinned: pinned, detailProjects: detail, queue: self.engineQueue)
            DispatchQueue.main.async {
                self.refreshRunning = false
                self.isLoading = false
                if snap != self.snapshot { self.snapshot = snap }
                self.applyHostedState()
                self.onSnapshot.forEach { $0() }
                if self.refreshPending { self.refreshPending = false; self.requestRefresh() }
            }
        }
    }

    /// Fold live state into hosted sessions, then fire notifications on transitions.
    private func applyHostedState() {
        let byID = Dictionary(uniqueKeysWithValues: snapshot.queue.map { ($0.sessionID, $0) })
        let liveByID = Dictionary(snapshot.live.map { ($0.sessionID, $0) }, uniquingKeysWith: { a, _ in a })
        for s in sessions {
            s.runStatus = liveByID[s.id]?.status
            var need = byID[s.id]?.need
            var hint = byID[s.id]?.hint
            if let prompt = s.screenPrompt, s.isRunning { need = .blocked; hint = prompt }
            if s.need != need { s.need = need }
            if s.hint != hint { s.hint = hint }
            if let t = byID[s.id]?.title, t != shortSessionLabel(s.id), s.title != t { s.title = t }
        }
        notifyTransitions()
    }

    // MARK: Derived

    /// The needs-you queue with screen-detected permission prompts folded in.
    var queue: [QueueEntry] {
        snapshot.queue.map { e in
            guard let s = session(e.sessionID), let p = s.screenPrompt else { return e }
            var e = e
            e.need = .blocked
            e.hint = p
            return e
        }.sorted { ($0.need, -$0.updatedAt) < ($1.need, -$1.updatedAt) }
    }

    var waitingCount: Int { queue.filter { $0.need.isWaiting }.count }
    var blockedCount: Int { queue.filter { $0.need == .blocked }.count }
    var workingCount: Int { queue.filter { $0.need == .working }.count }

    var railProjects: [String] { config.projects + snapshot.recentRail }

    /// Can rune open this live session? Hosted ones always; an idle one from a
    /// terminal can be resumed in a second view; ones owned by the Claude app
    /// (or mid-turn anywhere) are left alone.
    func canAttach(_ e: QueueEntry) -> Bool {
        if isHosted(e.sessionID) { return true }
        if e.entrypoint == "claude-desktop" { return false }
        return e.need == .yourTurn || e.need == .justFinished
    }

    func session(_ id: String) -> HostedSession? { sessions.first { $0.id == id } }
    func isHosted(_ id: String) -> Bool { session(id) != nil }

    var selectedSession: HostedSession? {
        if case .session(let id) = selection { return session(id) }
        return nil
    }

    /// The project new sessions go to: the selected one, else the selected
    /// session's, else the last used.
    var currentProject: String? {
        switch selection {
        case .project(let p): return p
        case .session(let id): return session(id)?.projectPath
        case .home: return config.selectedProject ?? config.projects.first ?? snapshot.recentRail.first
        }
    }

    func railStatus(for project: String) -> (Need, Int)? {
        let p = normalizeProjectPath(project)
        let mine = queue.filter { normalizeProjectPath($0.projectPath) == p }
        for need in [Need.blocked, .yourTurn, .working] {
            let n = mine.filter { need == .yourTurn ? ($0.need == .yourTurn || $0.need == .justFinished) : $0.need == need }.count
            if n > 0 { return (need, n) }
        }
        return nil
    }

    var terminalAppearance: TerminalAppearance {
        let s = config.settings
        let dark: Bool
        switch s.terminalTheme ?? .matchAppearance {
        case .alwaysDark: dark = true
        case .alwaysLight: dark = false
        case .matchAppearance:
            dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return TerminalAppearance(fontName: s.terminalFont, fontSize: CGFloat(s.terminalFontSize ?? 13),
                                  dark: dark, optionAsMeta: s.optionAsMeta ?? true)
    }

    func applyTerminalAppearance() {
        let a = terminalAppearance
        for s in sessions where s.started { a.apply(to: s.view) }
    }

    // MARK: Sessions

    private func wire(_ s: HostedSession) {
        s.onExit = { [weak self] s in self?.closeSession(s.id, terminate: false) }
        s.onBell = { s in
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            _ = s
        }
    }

    func ensureStarted(_ s: HostedSession) {
        guard !s.started else { return }
        s.start(preset: config.preset(for: s.projectPath), appearance: terminalAppearance)
    }

    @discardableResult
    func newSession(in project: String? = nil, seed: String? = nil) -> HostedSession? {
        guard let project = project ?? currentProject else {
            addProjectViaPanel()
            return nil
        }
        let s = HostedSession(id: UUID().uuidString.lowercased(), projectPath: project, title: projectName(project), seed: seed)
        wire(s)
        sessions.append(s)
        config.selectedProject = project
        ensureStarted(s)
        selection = .session(s.id)
        save()
        return s
    }

    /// Jump to a session: focus its tab if rune hosts it, else resume it here.
    func open(sessionID: String, project: String, title: String) {
        if let s = session(sessionID) {
            selection = .session(s.id)
            return
        }
        let s = HostedSession(id: sessionID, projectPath: project, title: title)
        wire(s)
        sessions.append(s)
        ensureStarted(s)
        selection = .session(s.id)
        save()
    }

    func runCommandSession(title: String, command: String, in dir: String = Paths.home.path) {
        let s = HostedSession(id: UUID().uuidString.lowercased(), projectPath: dir, title: title, kind: .command(command))
        wire(s)
        sessions.append(s)
        ensureStarted(s)
        selection = .session(s.id)
    }

    static let installerTitle = "Install Claude Code"

    var installerSession: HostedSession? {
        sessions.first { $0.title == Self.installerTitle && $0.kind != .claude && $0.isRunning }
    }

    func installClaude() {
        if let s = installerSession { selection = .session(s.id); return }
        runCommandSession(title: Self.installerTitle, command: ClaudeCLI.installScript)
    }

    /// Cheap check (no shell) for a freshly installed `claude`, so the
    /// dashboard updates on its own once an install finishes.
    private func checkForClaude() {
        guard claudePath == nil else { return }
        let candidates = ["\(Paths.home.path)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        guard candidates.contains(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return }
        claudePath = ClaudeCLI.locate(refresh: true)
    }

    func closeSession(_ id: String, terminate: Bool = true) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        let s = sessions[i]
        if terminate { s.terminate() }
        sessions.remove(at: i)
        if selection == .session(id) {
            if sessions.isEmpty { selection = .home } else { selection = .session(sessions[min(i, sessions.count - 1)].id) }
        }
        save()
    }

    func moveSessions(from: IndexSet, to: Int) {
        sessions.move(fromOffsets: from, toOffset: to)
        save()
    }

    func selectSession(offset: Int) {
        guard !sessions.isEmpty else { return }
        let cur = selectedSession.flatMap { s in sessions.firstIndex { $0.id == s.id } } ?? (offset > 0 ? -1 : 0)
        let next = (cur + offset + sessions.count) % sessions.count
        selection = .session(sessions[next].id)
    }

    func selectSession(number: Int) {
        guard number >= 1, number <= sessions.count else { return }
        selection = .session(sessions[number - 1].id)
    }

    private func selectionChanged(from old: Selection) {
        switch selection {
        case .session(let id):
            if let s = session(id) {
                ensureStarted(s)
                s.unseenActivity = false
                focusToken += 1
                config.selectedProject = s.projectPath
            }
        case .project(let p):
            config.selectedProject = p
            requestRefresh()
        case .home:
            break
        }
    }

    // MARK: Reply / permission

    /// Is it safe to type a reply? Never while a permission dialog is showing —
    /// Enter would answer the dialog instead.
    func canReply(_ id: String) -> Bool {
        guard let s = session(id), s.isRunning, s.screenPrompt == nil else { return false }
        return LiveSessions.read().contains { $0.sessionID == id }
    }

    @discardableResult
    func sendReply(_ id: String, text: String, focus: Bool = true) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, canReply(id), let s = session(id) else { return false }
        s.sendReply(t)
        if focus { selection = .session(id) }
        return true
    }

    /// Re-checks the dialog is still open at click time, so an already-answered
    /// prompt never gets a stray keystroke.
    @discardableResult
    func answerPermission(_ id: String, approve: Bool, focus: Bool = true) -> Bool {
        guard let s = session(id), s.isRunning else { return false }
        let stillBlocked = s.scanForPermissionPrompt() != nil || {
            let now = nowMillis()
            return LiveSessions.read().contains { ls in
                ls.sessionID == id && Classifier.classify(status: ls.status, updatedAt: ls.updatedAt, now: now,
                                                          hook: HookState.read(sessionID: id)).0 == .blocked
            }
        }()
        guard stillBlocked else { return false }
        s.answerPermission(approve: approve)
        s.screenPrompt = nil
        if focus { selection = .session(id) }
        requestRefresh()
        return true
    }

    // MARK: Projects

    func addProjectViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add Project"
        panel.message = "Choose project folders to pin in rune's sidebar."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { pin(url.path) }
        if let first = panel.urls.first { selection = .project(normalizeProjectPath(first.path)) }
    }

    func pin(_ path: String) {
        let p = normalizeProjectPath(path)
        guard !config.projects.contains(p) else { return }
        config.projects.append(p)
        save()
        requestRefresh()
    }

    func unpin(_ path: String) {
        let p = normalizeProjectPath(path)
        config.projects.removeAll { $0 == p }
        config.projectPresets.removeValue(forKey: p)
        if config.selectedProject == p { config.selectedProject = nil }
        save()
        requestRefresh()
    }

    func moveProjects(from: IndexSet, to: Int) {
        config.projects.move(fromOffsets: from, toOffset: to)
        save()
    }

    func setPreset(_ preset: ProjectPreset, for project: String) {
        config.setPreset(preset, for: project)
        save()
    }

    // MARK: Persistence

    func save() {
        config.openTabs = sessions.filter { $0.kind == .claude }.map {
            OpenTab(projectPath: $0.projectPath, sessionId: $0.id, title: $0.title)
        }
        config.save()
    }

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        change(&config.settings)
        save()
        applyTerminalAppearance()
        onSnapshot.forEach { $0() }
    }

    // MARK: Notifications

    private func notifyTransitions() {
        let entries = queue
        let s = config.settings
        let notifyHosted = s.notifyHosted ?? true
        let notifyExternal = s.notifyExternal ?? false
        var current: [String: Need] = [:]
        for e in entries {
            current[e.sessionID] = e.need
            let prev = lastNeeds[e.sessionID]
            guard prev != e.need else { continue }
            let hosted = isHosted(e.sessionID)
            guard hosted ? notifyHosted : notifyExternal else { continue }
            // Don't notify about what you're already looking at.
            if NSApp.isActive, selection == .session(e.sessionID) { continue }
            switch e.need {
            case .blocked where prev != nil || hosted:
                Notifier.post(entry: e, hosted: hosted, kind: .permission)
            case .justFinished where prev == .working, .yourTurn where prev == .working:
                Notifier.post(entry: e, hosted: hosted, kind: .finished)
            default:
                break
            }
            if hosted, e.need.isWaiting, selection != .session(e.sessionID) { session(e.sessionID)?.unseenActivity = true }
        }
        lastNeeds = current
    }
}
