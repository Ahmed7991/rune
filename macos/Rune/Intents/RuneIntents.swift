import AppIntents
import AppKit

/// A project on rune's sidebar, for Shortcuts and Spotlight.
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Project")
    static let defaultQuery = ProjectQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(abbreviateHome(id))")
    }
}

struct ProjectQuery: EntityStringQuery {
    @MainActor
    func all() -> [ProjectEntity] {
        AppModel.shared.railProjects.map { ProjectEntity(id: $0, name: projectName($0)) }
    }
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        identifiers.map { ProjectEntity(id: $0, name: projectName($0)) }
    }
    @MainActor
    func entities(matching string: String) async throws -> [ProjectEntity] {
        all().filter { Fuzzy.score(string, $0.name) != nil }
    }
    @MainActor
    func suggestedEntities() async throws -> [ProjectEntity] { all() }
}

struct NewClaudeSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Claude Session"
    static let description = IntentDescription("Opens rune and starts a new Claude Code session in a project.")
    static let openAppWhenRun = true

    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "First prompt", default: nil) var prompt: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Start a Claude session in \(\.$project)") { \.$prompt }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.showMainWindow()
        AppModel.shared.newSession(in: project.id, seed: prompt)
        return .result()
    }
}

struct OpenMissionControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Mission Control"
    static let description = IntentDescription("Shows rune's cross-project overview of every Claude session.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppDelegate.showMainWindow()
        AppModel.shared.selection = .home
        return .result()
    }
}

struct AgentsNeedingMeIntent: AppIntent {
    static let title: LocalizedStringResource = "Which Claude Sessions Need Me"
    static let description = IntentDescription("Tells you how many Claude sessions are waiting on you, and which.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let model = AppModel.shared
        let waiting = model.queue.filter { $0.need.isWaiting }
        let dialog: String
        if waiting.isEmpty {
            dialog = model.workingCount > 0 ? "Nothing needs you — \(model.workingCount) working." : "All quiet. No Claude sessions need you."
        } else {
            let names = waiting.prefix(3).map { "\($0.title) (\(projectName($0.projectPath)))" }.joined(separator: ", ")
            dialog = "\(waiting.count) waiting: \(names)\(waiting.count > 3 ? ", …" : "")."
        }
        return .result(value: waiting.count, dialog: IntentDialog(stringLiteral: dialog))
    }
}

struct RuneShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewClaudeSessionIntent(),
                    phrases: ["Start a Claude session in \(\.$project) with \(.applicationName)",
                              "New \(.applicationName) session in \(\.$project)"],
                    shortTitle: "New Claude Session", systemImageName: "plus.bubble")
        AppShortcut(intent: AgentsNeedingMeIntent(),
                    phrases: ["Which Claude sessions need me in \(.applicationName)",
                              "What needs me in \(.applicationName)"],
                    shortTitle: "Sessions Needing Me", systemImageName: "bell.badge")
        AppShortcut(intent: OpenMissionControlIntent(),
                    phrases: ["Open \(.applicationName) Mission Control"],
                    shortTitle: "Mission Control", systemImageName: "square.grid.2x2")
    }
}
