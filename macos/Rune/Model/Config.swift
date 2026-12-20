import Foundation

/// One restorable session tab.
struct OpenTab: Codable, Equatable {
    var projectPath: String
    var sessionId: String
    var title: String = ""

    init(projectPath: String, sessionId: String, title: String = "") {
        self.projectPath = projectPath; self.sessionId = sessionId; self.title = title
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        projectPath = try c.decode(String.self, forKey: .projectPath)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    }
}

/// Per-project launch preset. nil = use Claude's own default (pass no flag).
struct ProjectPreset: Codable, Equatable {
    var model: String?
    var permissionMode: String?
    var isDefault: Bool { model == nil && permissionMode == nil }

    /// Allowlists — only these values are ever passed to `claude`.
    static let models = ["opus", "sonnet", "haiku", "fable"]
    static let permissionModes = ["acceptEdits", "plan", "bypassPermissions"]

    var flags: [String] {
        var out: [String] = []
        if let m = model, Self.models.contains(m) { out += ["--model", m] }
        if let p = permissionMode, Self.permissionModes.contains(p) { out += ["--permission-mode", p] }
        return out
    }
}

struct Playbook: Codable, Equatable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var prompt: String

    enum CodingKeys: String, CodingKey { case name, prompt }
    init(name: String, prompt: String) { self.name = name; self.prompt = prompt }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        prompt = try c.decode(String.self, forKey: .prompt)
    }
}

enum AppearancePref: String, Codable, CaseIterable { case system, light, dark }
enum TerminalThemePref: String, Codable, CaseIterable { case matchAppearance, alwaysDark, alwaysLight }

/// Mac-specific settings live alongside the Linux keys (which we keep, so the
/// same config file shape works on both platforms).
struct AppSettings: Codable, Equatable {
    var terminalFont: String?
    var preferDark: Bool?
    var gskRenderer: String?
    // macOS additions
    var terminalFontSize: Double?
    var appearance: AppearancePref?
    var terminalTheme: TerminalThemePref?
    var optionAsMeta: Bool?
    var showMenuBarItem: Bool?
    var showDockBadge: Bool?
    var notifyHosted: Bool?
    var notifyExternal: Bool?
    var confirmQuitWithRunning: Bool?

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        terminalFont = try? c.decodeIfPresent(String.self, forKey: .terminalFont)
        preferDark = try? c.decodeIfPresent(Bool.self, forKey: .preferDark)
        gskRenderer = try? c.decodeIfPresent(String.self, forKey: .gskRenderer)
        terminalFontSize = try? c.decodeIfPresent(Double.self, forKey: .terminalFontSize)
        appearance = try? c.decodeIfPresent(AppearancePref.self, forKey: .appearance)
        terminalTheme = try? c.decodeIfPresent(TerminalThemePref.self, forKey: .terminalTheme)
        optionAsMeta = try? c.decodeIfPresent(Bool.self, forKey: .optionAsMeta)
        showMenuBarItem = try? c.decodeIfPresent(Bool.self, forKey: .showMenuBarItem)
        showDockBadge = try? c.decodeIfPresent(Bool.self, forKey: .showDockBadge)
        notifyHosted = try? c.decodeIfPresent(Bool.self, forKey: .notifyHosted)
        notifyExternal = try? c.decodeIfPresent(Bool.self, forKey: .notifyExternal)
        confirmQuitWithRunning = try? c.decodeIfPresent(Bool.self, forKey: .confirmQuitWithRunning)
    }
}

struct Config: Codable, Equatable {
    var projects: [String] = []
    var openTabs: [OpenTab] = []
    var selectedProject: String?
    var settings = AppSettings()
    var projectPresets: [String: ProjectPreset] = [:]
    var playbooks: [Playbook] = []

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        projects = (try? c.decodeIfPresent([String].self, forKey: .projects)) ?? []
        openTabs = (try? c.decodeIfPresent([OpenTab].self, forKey: .openTabs)) ?? []
        selectedProject = try? c.decodeIfPresent(String.self, forKey: .selectedProject)
        settings = (try? c.decodeIfPresent(AppSettings.self, forKey: .settings)) ?? AppSettings()
        projectPresets = (try? c.decodeIfPresent([String: ProjectPreset].self, forKey: .projectPresets)) ?? [:]
        playbooks = (try? c.decodeIfPresent([Playbook].self, forKey: .playbooks)) ?? []
    }

    func preset(for project: String) -> ProjectPreset {
        projectPresets[normalizeProjectPath(project)] ?? ProjectPreset()
    }

    mutating func setPreset(_ preset: ProjectPreset, for project: String) {
        let key = normalizeProjectPath(project)
        if preset.isDefault { projectPresets.removeValue(forKey: key) } else { projectPresets[key] = preset }
    }

    @discardableResult
    mutating func movePlaybook(at index: Int, up: Bool) -> Bool {
        guard index >= 0, index < playbooks.count else { return false }
        let target = up ? index - 1 : index + 1
        guard target >= 0, target < playbooks.count else { return false }
        playbooks.swapAt(index, target)
        return true
    }

    // MARK: Persistence — ~/Library/Application Support/rune/config.json

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rune", isDirectory: true)
    }
    static var fileURL: URL { directory.appendingPathComponent("config.json") }
    /// The Linux build's location; imported once on first run if present.
    static var linuxFileURL: URL { Paths.home.appendingPathComponent(".config/rune/config.json") }

    static func load() -> Config {
        let url = fileURL
        if let data = try? Data(contentsOf: url) {
            if let cfg = try? JSONDecoder().decode(Config.self, from: data) { return cfg }
            // Unparseable: keep it as .corrupt for recovery, start fresh.
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
            return Config()
        }
        if let data = try? Data(contentsOf: linuxFileURL), var cfg = try? JSONDecoder().decode(Config.self, from: data) {
            cfg.projects = cfg.projects.filter { FileManager.default.fileExists(atPath: $0) }
            cfg.openTabs = []
            return cfg
        }
        return Config()
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try enc.encode(self)
            if let old = try? Data(contentsOf: Self.fileURL), old != data {
                try? writePrivateAtomically(old, to: Self.fileURL.appendingPathExtension("bak"))
            }
            try writePrivateAtomically(data, to: Self.fileURL)
        } catch {
            NSLog("rune: failed to save config: \(error)")
        }
    }
}
