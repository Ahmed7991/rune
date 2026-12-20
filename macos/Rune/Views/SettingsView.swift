import SwiftUI
import ServiceManagement
import UserNotifications

enum SettingsTab: String, Hashable { case general, terminal, notifications, claude, playbooks }

final class SettingsRouter: ObservableObject {
    static let shared = SettingsRouter()
    @Published var tab: SettingsTab = .general
}

struct SettingsView: View {
    @ObservedObject private var router = SettingsRouter.shared

    var body: some View {
        TabView(selection: $router.tab) {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }.tag(SettingsTab.general)
            TerminalSettings().tabItem { Label("Terminal", systemImage: "terminal") }.tag(SettingsTab.terminal)
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell.badge") }.tag(SettingsTab.notifications)
            ClaudeSettings().tabItem { Label("Claude", systemImage: "sparkles") }.tag(SettingsTab.claude)
            PlaybooksSettings().tabItem { Label("Playbooks", systemImage: "text.badge.star") }.tag(SettingsTab.playbooks)
        }
        .frame(width: 560)
        .environment(AppModel.shared)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        let s = model.config.settings
        Form {
            Picker("Appearance", selection: Binding(get: { s.appearance ?? .system },
                                                    set: { v in model.updateSettings { $0.appearance = v }; AppDelegate.applyAppearance() })) {
                Text("Match System").tag(AppearancePref.system)
                Text("Light").tag(AppearancePref.light)
                Text("Dark").tag(AppearancePref.dark)
            }
            Section {
                Toggle("Show rune in the menu bar", isOn: Binding(get: { s.showMenuBarItem ?? true },
                                                                  set: { v in model.updateSettings { $0.showMenuBarItem = v } }))
                Toggle("Show waiting count on the Dock icon", isOn: Binding(get: { s.showDockBadge ?? true },
                                                                           set: { v in model.updateSettings { $0.showDockBadge = v } }))
                Toggle("Open at login", isOn: Binding(get: { loginItem }, set: { v in
                    do {
                        if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        loginError = nil
                    } catch { loginError = error.localizedDescription }
                    loginItem = SMAppService.mainApp.status == .enabled
                }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Ask before quitting while sessions are running", isOn: Binding(get: { s.confirmQuitWithRunning ?? true },
                                                                                       set: { v in model.updateSettings { $0.confirmQuitWithRunning = v } }))
            }
        }
        .formStyle(.grouped)
        .frame(height: 300)
    }
}

private struct TerminalSettings: View {
    @Environment(AppModel.self) private var model
    @State private var fontName = ""

    static let monoFonts: [String] = {
        let fm = NSFontManager.shared
        return fm.availableFontFamilies.filter { fam in
            guard let f = NSFont(name: fam, size: 12) else { return false }
            return f.isFixedPitch || fm.traits(of: f).contains(.fixedPitchFontMask)
        }.sorted()
    }()

    var body: some View {
        let s = model.config.settings
        Form {
            Picker("Font", selection: Binding(get: { s.terminalFont ?? "" }, set: { v in model.updateSettings { $0.terminalFont = v.isEmpty ? nil : v } })) {
                Text("SF Mono (System)").tag("")
                Divider()
                ForEach(Self.monoFonts, id: \.self) { Text($0).tag($0) }
            }
            LabeledContent("Size") {
                HStack {
                    Slider(value: Binding(get: { s.terminalFontSize ?? 13 }, set: { v in model.updateSettings { $0.terminalFontSize = v.rounded() } }),
                           in: 9...24, step: 1)
                    Text("\(Int(s.terminalFontSize ?? 13)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            Picker("Colours", selection: Binding(get: { s.terminalTheme ?? .matchAppearance }, set: { v in model.updateSettings { $0.terminalTheme = v } })) {
                Text("Match Appearance").tag(TerminalThemePref.matchAppearance)
                Text("Always Dark").tag(TerminalThemePref.alwaysDark)
                Text("Always Light").tag(TerminalThemePref.alwaysLight)
            }
            Toggle(isOn: Binding(get: { s.optionAsMeta ?? true }, set: { v in model.updateSettings { $0.optionAsMeta = v } })) {
                Text("Use Option as Meta key")
                Text("Turn off to type special characters with Option (e.g. ⌥3 for #).")
            }
            Section {
                Text("Tip: ⌘V pastes files and screenshots as attachments; you can also drag files from Finder onto a session.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 330)
    }
}

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model
    @State private var authorized: UNAuthorizationStatus = .notDetermined

    var body: some View {
        let s = model.config.settings
        Form {
            Toggle(isOn: Binding(get: { s.notifyHosted ?? true }, set: { v in model.updateSettings { $0.notifyHosted = v } })) {
                Text("Sessions running in rune")
                Text("Finished turns (with an inline Reply) and permission requests (with Approve / Deny).")
            }
            Toggle(isOn: Binding(get: { s.notifyExternal ?? false }, set: { v in model.updateSettings { $0.notifyExternal = v } })) {
                Text("Claude sessions elsewhere on this Mac")
                Text("Terminal, editors, the Claude app. Those apps may already notify you.")
            }
            Section {
                LabeledContent("System permission") {
                    HStack {
                        Text(authorized == .authorized || authorized == .provisional ? "Allowed" : authorized == .denied ? "Off" : "Not set")
                            .foregroundStyle(.secondary)
                        Button("Open System Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 260)
        .task {
            authorized = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
}

private struct ClaudeSettings: View {
    @Environment(AppModel.self) private var model
    @State private var hooksMessage: String?
    @State private var hooksError = false
    @State private var slMessage: String?
    @State private var slError = false

    var body: some View {
        Form {
            Section("Claude Code") {
                LabeledContent("CLI") {
                    if let p = model.claudePath {
                        Text(abbreviateHome(p)).textSelection(.enabled).foregroundStyle(.secondary)
                    } else {
                        Text("Not found").foregroundStyle(.orange)
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { model.hooksOn }, set: { setHooks($0) })) {
                    Text("Exact awaiting-input status")
                    Text("Adds three hooks to ~/.claude/settings.json so rune knows exactly when a session is waiting for a permission vs. your next prompt, and what it’s working on. Backed up first; fully reversible.")
                }
                if let hooksMessage { Text(hooksMessage).font(.caption).foregroundStyle(hooksError ? .red : .secondary) }
                Toggle(isOn: Binding(get: { model.statusLineOn }, set: { setStatusLine($0) })) {
                    Text("Show cost in Claude’s status line")
                    Text("Chains rune’s ~$ estimate onto your current statusLine (yours is kept and restored if you turn this off).")
                }
                if let slMessage { Text(slMessage).font(.caption).foregroundStyle(slError ? .red : .secondary) }
            } header: {
                Text("Integration")
            } footer: {
                Text("Even without hooks, rune spots permission dialogs in sessions it hosts by reading their screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 400)
    }

    func setHooks(_ on: Bool) {
        do {
            if on {
                let bak = try Installers.installHooks()
                hooksMessage = bak.map { "On — settings.json backed up to \($0)." } ?? "On — created ~/.claude/settings.json with the hooks."
            } else {
                try Installers.uninstallHooks()
                hooksMessage = "Off — rune’s hooks removed; settings.json restored."
            }
            hooksError = false
        } catch {
            hooksMessage = "Couldn’t \(on ? "enable" : "disable") hooks: \(error.localizedDescription)"
            hooksError = true
        }
        model.hooksOn = Installers.hooksInstalled()
        model.requestRefresh()
    }

    func setStatusLine(_ on: Bool) {
        do {
            if on {
                try Installers.installStatusLine()
                slMessage = "On — applies to sessions started from now (previous statusLine chained, not replaced)."
            } else {
                try Installers.uninstallStatusLine()
                slMessage = "Off — your previous statusLine is restored."
            }
            slError = false
        } catch {
            slMessage = "Couldn’t \(on ? "enable" : "disable") the cost line: \(error.localizedDescription)"
            slError = true
        }
        model.statusLineOn = Installers.statusLineInstalled()
    }
}

struct PlaybooksSettings: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Playbook.ID?
    @State private var name = ""
    @State private var prompt = ""

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    if model.config.playbooks.isEmpty {
                        Text("e.g. review — adversarially review the working diff").italic().foregroundStyle(.tertiary)
                        Text("e.g. ship — run the tests, then commit").italic().foregroundStyle(.tertiary)
                    }
                    ForEach(model.config.playbooks) { pb in
                        Text(pb.name).tag(pb.id)
                    }
                    .onMove { from, to in
                        model.config.playbooks.move(fromOffsets: from, toOffset: to)
                        model.save()
                    }
                }
                Divider()
                HStack(spacing: 0) {
                    Button { selection = nil; name = ""; prompt = "" } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    Button {
                        if let id = selection { model.config.playbooks.removeAll { $0.id == id }; model.save(); selection = nil; name = ""; prompt = "" }
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(4)
            }
            .frame(minWidth: 160, maxWidth: 200)

            VStack(alignment: .leading, spacing: 8) {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                TextEditor(text: $prompt)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                HStack {
                    Text("Fire a playbook from the ＋ toolbar menu, ⌘K, or a Reply.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(selection == nil ? "Add" : "Save") { save() }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(12)
        }
        .frame(height: 340)
        .onChange(of: selection) { _, id in
            if let pb = model.config.playbooks.first(where: { $0.id == id }) { name = pb.name; prompt = pb.prompt }
        }
    }

    func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = selection, let i = model.config.playbooks.firstIndex(where: { $0.id == id }) {
            model.config.playbooks[i].name = n
            model.config.playbooks[i].prompt = p
        } else {
            let pb = Playbook(name: n, prompt: p)
            model.config.playbooks.append(pb)
            selection = pb.id
        }
        model.save()
    }
}
