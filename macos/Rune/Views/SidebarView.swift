import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let selection = Binding<Selection?>(
            get: { model.selection },
            set: { if let s = $0 { model.selection = s } }
        )
        List(selection: selection) {
            Label {
                HStack {
                    Text("Mission Control")
                    Spacer()
                    if model.waitingCount > 0 {
                        Text("\(model.waitingCount)")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(model.blockedCount > 0 ? Need.blocked.color : Need.yourTurn.color, in: Capsule())
                    }
                }
            } icon: {
                Image(systemName: "square.grid.2x2")
            }
            .tag(Selection.home)

            if !model.sessions.isEmpty {
                Section("Sessions") {
                    ForEach(model.sessions) { s in
                        SessionSidebarRow(session: s).tag(Selection.session(s.id))
                    }
                    .onMove { model.moveSessions(from: $0, to: $1) }
                }
            }

            if !model.config.projects.isEmpty {
                Section("Projects") {
                    ForEach(model.config.projects, id: \.self) { p in
                        ProjectSidebarRow(path: p, pinned: true).tag(Selection.project(p))
                    }
                    .onMove { model.moveProjects(from: $0, to: $1) }
                }
            }

            if !model.snapshot.recentRail.isEmpty {
                Section("Recent") {
                    ForEach(model.snapshot.recentRail, id: \.self) { p in
                        ProjectSidebarRow(path: p, pinned: false).tag(Selection.project(p))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 8) {
                Button {
                    model.addProjectViaPanel()
                } label: {
                    Label("Add Project", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .help("Pin a project folder to the sidebar (⌘O)")
                Spacer()
                LiveIndicator()
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}

private struct LiveIndicator: View {
    @Environment(AppModel.self) private var model
    @State private var on = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Color(hex: 0x34c759)).frame(width: 6, height: 6)
                .opacity(on ? 1 : 0.35)
                .animation(.easeInOut(duration: 1.2).repeatForever(), value: on)
            Text("Live").foregroundStyle(.secondary)
        }
        .font(.caption)
        .onAppear { on = true }
        .help("Watching ~/.claude · \(model.snapshot.live.count) Claude session\(model.snapshot.live.count == 1 ? "" : "s") running on this Mac")
    }
}

private struct SessionSidebarRow: View {
    @Environment(AppModel.self) private var model
    let session: HostedSession

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(need: session.need, running: session.isRunning || !session.started)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle).lineLimit(1)
                    .fontWeight(session.unseenActivity ? .semibold : .regular)
                HStack(spacing: 4) {
                    Swatch(project: session.projectPath, size: 6)
                    Text(projectName(session.projectPath)).lineLimit(1)
                    if !session.started { Text("· paused").foregroundStyle(.tertiary) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Close Session") { model.closeSession(session.id) }
            Divider()
            Button("Reveal Project in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.projectPath) }
            Button("Launch Settings…") { model.presetTarget = session.projectPath }
        }
    }
}

private struct ProjectSidebarRow: View {
    @Environment(AppModel.self) private var model
    let path: String
    let pinned: Bool

    var body: some View {
        HStack(spacing: 8) {
            Swatch(project: path, size: 10)
            Text(projectName(path)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(pinned ? .primary : .secondary)
            Spacer()
            if let (need, n) = model.railStatus(for: path) {
                Text("\(n)")
                    .font(.caption2.weight(.bold)).monospacedDigit()
                    .foregroundStyle(need == .working ? need.color : .white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(need == .working ? need.color.opacity(0.18) : need.color, in: Capsule())
                    .help("\(n) session\(n == 1 ? "" : "s") \(need == .blocked ? "paused on a permission" : need == .working ? "working" : "waiting on you")")
            }
        }
        .help(abbreviateHome(path) + (pinned ? "" : "\nAuto-detected from recent activity"))
        .contextMenu {
            Button("New Session") { model.newSession(in: path) }
            Menu("New Session with Playbook") {
                ForEach(model.config.playbooks) { pb in
                    Button(pb.name) { model.newSession(in: path, seed: pb.prompt) }
                }
                if model.config.playbooks.isEmpty { Text("No playbooks yet") }
            }
            Divider()
            Button("Launch Settings…") { model.presetTarget = path }
            Button("Reveal in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
            Button("Open in Terminal") { ProjectActions.openInTerminal(path) }
            Divider()
            if pinned {
                Button("Remove from Sidebar") { model.unpin(path) }
            } else {
                Button("Pin to Sidebar") { model.pin(path) }
            }
        }
    }
}

enum ProjectActions {
    static func openInTerminal(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if let term = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.open([url], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}
