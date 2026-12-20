import AppKit
import SwiftTerm
import Observation

/// One `claude` session rune hosts in its own PTY.
@MainActor
@Observable
final class HostedSession: Identifiable {
    enum Kind: Equatable { case claude, command(String) }

    let id: String
    let projectPath: String
    let kind: Kind
    var title: String
    /// Live title the TUI sets via OSC 0/2 (Claude puts the topic there).
    var terminalTitle: String = ""
    var seed: String?
    private(set) var started = false
    private(set) var exited = false
    var runStatus: RunStatus?
    var need: Need?
    var hint: String?
    /// Detected straight from the screen: a permission dialog is showing.
    var screenPrompt: String?
    var unseenActivity = false

    @ObservationIgnored private(set) var view: RuneTerminalView!
    @ObservationIgnored var onExit: ((HostedSession) -> Void)?
    @ObservationIgnored var onBell: ((HostedSession) -> Void)?
    @ObservationIgnored private let bridge = DelegateBridge()

    init(id: String, projectPath: String, title: String, seed: String? = nil, kind: Kind = .claude) {
        self.id = id
        self.projectPath = projectPath
        self.title = title
        self.seed = seed
        self.kind = kind
        let v = RuneTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        v.session = self
        view = v
        bridge.owner = self
        v.processDelegate = bridge
    }

    var displayTitle: String {
        if !title.isEmpty && title != projectName(projectPath) { return title }
        let t = Self.cleanTerminalTitle(terminalTitle)
        return t.isEmpty ? (title.isEmpty ? projectName(projectPath) : title) : t
    }

    static func cleanTerminalTitle(_ s: String) -> String {
        // Claude prefixes a spinner/status glyph ("✳ Fix login"). Drop leading
        // non-alphanumerics, then sanitize.
        let trimmed = s.drop { !($0.isLetter || $0.isNumber) }
        let t = sanitizeTitle(String(trimmed), max: 80)
        return t == "Claude Code" ? "" : t
    }

    // MARK: Launch

    /// Start the process (lazily — restored tabs only spawn when first shown).
    func start(preset: ProjectPreset, appearance: TerminalAppearance) {
        guard !started else { return }
        started = true
        appearance.apply(to: view)
        let shell = ClaudeCLI.scriptShell
        var env = ClaudeCLI.sessionEnvironment()
        let script: String
        var args: [String] = []
        switch kind {
        case .claude:
            if let claude = ClaudeCLI.locate() {
                env.append("RUNE_CLAUDE=\(claude)")
                script = "\"$RUNE_CLAUDE\" \"$@\"; exec \"$SHELL\" -l"
            } else {
                script = "printf '\\033[1mClaude Code is not installed.\\033[0m\\r\\nInstall it from the rune dashboard, or run: \(ClaudeCLI.installCommand)\\r\\n\\r\\n'; exec \"$SHELL\" -l"
            }
            let resume = Paths.transcriptExists(project: projectPath, session: id)
            args = [resume ? "--resume" : "--session-id", id] + preset.flags
            // A resume never seeds: a stray prompt would fire into old context.
            if !resume, let seed, !seed.isEmpty { args += ["--", seed] }
        case .command(let cmd):
            env.append("RUNE_CMD=\(cmd)")
            script = "eval \"$RUNE_CMD\"; echo; echo '[rune] Done — press ⌘W to close.'; exec \"$SHELL\" -l"
        }
        seed = nil
        view.startProcess(executable: shell, args: ["-l", "-c", script, "rune"] + args,
                          environment: env, execName: nil, currentDirectory: projectPath)
    }

    var isRunning: Bool { started && !exited }

    func terminate() {
        guard started, !exited else { return }
        view.terminate()
        exited = true
    }

    // MARK: Input

    /// Type a reply into the session and submit it. Multi-line text goes as one
    /// bracketed paste so newlines don't submit early.
    func sendReply(_ text: String) {
        view.send(Self.replyBytes(text))
    }

    static func replyBytes(_ text: String) -> [UInt8] {
        if text.contains("\n") || text.contains("\u{1b}") {
            let cleaned = text.replacingOccurrences(of: "\u{1b}[201~", with: "")
            return Array("\u{1b}[200~".utf8) + Array(cleaned.utf8) + Array("\u{1b}[201~".utf8) + [13]
        }
        return Array(text.utf8) + [13]
    }

    /// Answer Claude's permission dialog: "1" = yes, this action only (never
    /// "always allow"); Esc = no.
    func answerPermission(approve: Bool) {
        view.send(approve ? [UInt8(ascii: "1")] : [0x1b])
    }

    // MARK: Screen inspection

    /// Look at the live screen for Claude's permission dialog. Returns the
    /// question line ("Do you want to make this edit to foo.swift?") if shown.
    func scanForPermissionPrompt() -> String? {
        guard isRunning, let snap = view.terminalContentSnapshot(region: .history(maximumScrollbackRows: -1)) else { return nil }
        let lines = snap.rows.suffix(40).map { $0.text }
        guard lines.contains(where: { $0.range(of: #"^\s*[❯›>]?\s*1\.\s+Yes\b"#, options: .regularExpression) != nil }) else { return nil }
        guard let q = lines.last(where: { $0.contains("Do you want to") || $0.contains("Would you like to") }) else { return nil }
        let text = q.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│|")))
        return sanitizeTitle(text, max: 90)
    }

    fileprivate func processExited() {
        exited = true
        onExit?(self)
    }

    /// SwiftTerm's delegate protocol, kept off the observable model.
    private final class DelegateBridge: NSObject, LocalProcessTerminalViewDelegate {
        weak var owner: HostedSession?
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            DispatchQueue.main.async { self.owner?.terminalTitle = title }
        }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) {
            DispatchQueue.main.async { self.owner?.processExited() }
        }
        func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
            DispatchQueue.main.async { if let o = self.owner { o.onBell?(o) } }
        }
    }
}
