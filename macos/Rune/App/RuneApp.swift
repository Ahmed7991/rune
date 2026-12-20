import SwiftUI
import AppKit

@main
struct RuneApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            SettingsView()
        }
        .commands { RuneCommands() }
    }
}

struct RuneCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Session") { AppModel.shared.newSession() }
                .keyboardShortcut("t", modifiers: .command)
            Button("New Session in Project…") { QuickSwitcher.shared.show(over: AppDelegate.mainWindow) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Add Project Folder…") { AppModel.shared.addProjectViaPanel() }
                .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("New Window") { AppDelegate.showMainWindow() }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(after: .textEditing) {
            Button("Find…") { AppDelegate.sendFind(.showFindPanel) }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find Next") { AppDelegate.sendFind(.next) }
                .keyboardShortcut("g", modifiers: .command)
            Button("Find Previous") { AppDelegate.sendFind(.previous) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
        }
        CommandMenu("Go") {
            Button("Mission Control") { AppDelegate.showMainWindow(); AppModel.shared.selection = .home }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("Go to Session or Project…") { QuickSwitcher.shared.toggle(over: AppDelegate.mainWindow) }
                .keyboardShortcut("k", modifiers: .command)
            Divider()
            Button("Next Session") { AppModel.shared.selectSession(offset: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { AppModel.shared.selectSession(offset: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Divider()
            ForEach(1..<10) { n in
                Button("Session \(n)") { AppModel.shared.selectSession(number: n) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
            }
        }
        CommandMenu("Session") {
            Button("Reply…") {
                let m = AppModel.shared
                if let s = m.selectedSession { m.replyTarget = .init(id: s.id, title: s.displayTitle, projectPath: s.projectPath) }
            }
            .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Approve Permission Once") {
                if let s = AppModel.shared.selectedSession { AppModel.shared.answerPermission(s.id, approve: true) }
            }
            .keyboardShortcut(.return, modifiers: .command)
            Button("Deny Permission") {
                if let s = AppModel.shared.selectedSession { AppModel.shared.answerPermission(s.id, approve: false) }
            }
            .keyboardShortcut(.escape, modifiers: .command)
            Divider()
            Button("Launch Settings for Project…") {
                AppModel.shared.presetTarget = AppModel.shared.currentProject
            }
            Button("Reveal Project in Finder") {
                if let p = AppModel.shared.currentProject { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p) }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Open Project in Terminal") {
                if let p = AppModel.shared.currentProject { ProjectActions.openInTerminal(p) }
            }
            Divider()
            Button("Bigger Text") { AppModel.shared.updateSettings { $0.terminalFontSize = min(($0.terminalFontSize ?? 13) + 1, 28) } }
                .keyboardShortcut("+", modifiers: .command)
            Button("Smaller Text") { AppModel.shared.updateSettings { $0.terminalFontSize = max(($0.terminalFontSize ?? 13) - 1, 8) } }
                .keyboardShortcut("-", modifiers: .command)
            Button("Default Text Size") { AppModel.shared.updateSettings { $0.terminalFontSize = nil } }
                .keyboardShortcut("0", modifiers: .command)
        }
        CommandGroup(replacing: .help) {
            Link("Claude Code Documentation", destination: URL(string: "https://docs.anthropic.com/en/docs/claude-code")!)
            Link("rune on GitHub", destination: URL(string: "https://github.com/Ahmed7991/rune")!)
        }
    }
}
