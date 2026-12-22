import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                GreetingHeader()
                if model.claudePath == nil && !model.isLoading { InstallClaudeBanner() }
                if !model.queue.isEmpty { NeedsYouBoard() }
                if !model.railProjects.isEmpty { ProjectGrid() }
                if !model.snapshot.recents.isEmpty { RecentSessions() }
                if model.railProjects.isEmpty && model.queue.isEmpty && !model.isLoading { EmptyWelcome() }
                Footer()
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
        .background(.background)
    }
}

// MARK: Greeting

private struct GreetingHeader: View {
    @Environment(AppModel.self) private var model

    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let tod = h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        let name = first.count >= 2 && first.allSatisfy(\.isLetter) ? first : ""
        return name.isEmpty ? tod : "\(tod), \(name)"
    }

    var headline: String {
        if model.isLoading { return "Reading your sessions…" }
        let w = model.waitingCount, k = model.workingCount
        if w == 0 { return k == 0 ? "All quiet." : "\(k) agent\(k == 1 ? "" : "s") working." }
        return w == 1 ? "1 agent wants you." : "\(w) agents want you."
    }

    var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting).font(.title3).foregroundStyle(.secondary)
                Text(headline).font(.system(size: 30, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                    .animation(.snappy, value: headline)
            }
            Spacer()
            HStack(spacing: 8) {
                if model.blockedCount > 0 { GlancePill(need: .blocked, text: "\(model.blockedCount) blocked") }
                let w = model.waitingCount - model.blockedCount
                if w > 0 { GlancePill(need: .yourTurn, text: "\(w) waiting") }
                if model.workingCount > 0 { GlancePill(need: .working, text: "\(model.workingCount) working") }
            }
        }
    }
}

private struct GlancePill: View {
    var need: Need
    var text: String
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(need.color).frame(width: 7, height: 7)
            Text(text).monospacedDigit()
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(need.color.opacity(0.12), in: Capsule())
    }
}

// MARK: Needs you

private struct NeedsYouBoard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Needs You",
                          trailing: model.waitingCount > 0
                            ? "\(model.waitingCount) waiting across all projects"
                            : "Everything’s running — nothing needs you yet.")
            VStack(spacing: 0) {
                ForEach(Array(model.queue.enumerated()), id: \.element.id) { i, e in
                    if i > 0 { Divider().padding(.leading, 16) }
                    CommandRow(entry: e)
                }
            }
            .card()
            .animation(.snappy, value: model.queue.map(\.id))
        }
    }
}

private struct CommandRow: View {
    @Environment(AppModel.self) private var model
    let entry: QueueEntry
    @State private var hover = false

    var hosted: Bool { model.isHosted(entry.sessionID) }
    var elsewhere: String { entry.entrypoint == "claude-desktop" ? "Claude app" : "another terminal" }
    var attachable: Bool { model.canAttach(entry) }

    var hintText: String? {
        guard let h = entry.hint, !h.isEmpty else { return nil }
        switch entry.need {
        case .blocked: return h.hasPrefix("Do you") || h.hasPrefix("Would you") ? h : "Wants to use \(h)"
        case .working: return h
        default: return "Last: \(h)"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 2).fill(entry.need.color).frame(width: 3).padding(.vertical, 6)
            NeedPill(need: entry.need).frame(width: 118, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Swatch(project: entry.projectPath, size: 7)
                    Text(projectName(entry.projectPath)).foregroundStyle(ProjectPalette.color(for: entry.projectPath))
                    let t = relativeTime(ms: entry.activeAt)
                    if !t.isEmpty { Text("· \(t)").foregroundStyle(.secondary) }
                    if !hosted { Text("· \(elsewhere)").foregroundStyle(.tertiary) }
                }
                .font(.caption)
                if let h = hintText {
                    Text("↳ " + h).font(.caption).italic().foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            CostText(usd: entry.costUSD)
            actions
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .background(hover && attachable ? Color.primary.opacity(0.04) : .clear)
        .opacity(attachable ? 1 : 0.6)
        .onHover { hover = $0 }
        .onTapGesture { if attachable { model.open(sessionID: entry.sessionID, project: entry.projectPath, title: entry.title) } }
        .help(hosted ? "Open in rune" : attachable
              ? "Running in \(elsewhere) — opens a second view here (rune can’t attach to a process it didn’t start)."
              : entry.entrypoint == "claude-desktop" ? "This session lives in the Claude app — answer it there."
              : "Mid-turn in \(elsewhere) — rune can’t attach to a session it didn’t start.")
    }

    @ViewBuilder var actions: some View {
        if hosted && entry.need == .blocked {
            HStack(spacing: 6) {
                Button("Deny") { model.answerPermission(entry.sessionID, approve: false) }
                    .help("Sends Esc — cancels this request; Claude will ask what to do instead.")
                Button("Approve") { model.answerPermission(entry.sessionID, approve: true) }
                    .buttonStyle(.borderedProminent).tint(Need.working.color)
                    .help("Allows this action only (never “always allow”).")
            }
            .controlSize(.regular)
        } else if hosted && (entry.need == .yourTurn || entry.need == .justFinished) {
            Button("Reply…") {
                model.replyTarget = .init(id: entry.sessionID, title: entry.title, projectPath: entry.projectPath)
            }
            .buttonStyle(.borderedProminent)
            .help("Send a message to this session from here.")
        } else if hosted {
            Button("Watch") { model.open(sessionID: entry.sessionID, project: entry.projectPath, title: entry.title) }
        } else if attachable {
            Button(entry.need == .justFinished ? "Review" : "Open Here") {
                model.open(sessionID: entry.sessionID, project: entry.projectPath, title: entry.title)
            }
        } else {
            Color.clear.frame(width: 60)
        }
    }
}

// MARK: Projects

private struct ProjectGrid: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Projects")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 12)], spacing: 12) {
                ForEach(model.railProjects, id: \.self) { p in
                    ProjectCard(path: p, pinned: model.config.projects.contains(p))
                }
            }
        }
    }
}

private struct ProjectCard: View {
    @Environment(AppModel.self) private var model
    let path: String
    let pinned: Bool
    @State private var hover = false

    var body: some View {
        let stats = model.snapshot.stats[path]
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Swatch(project: path, size: 11)
                Text(projectName(path)).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let (need, n) = model.railStatus(for: path) {
                    HStack(spacing: 3) { Circle().fill(need.color).frame(width: 6, height: 6); Text("\(n)") }
                        .font(.caption.weight(.semibold)).foregroundStyle(need.color)
                }
                // On hover the corner icon becomes the "new session" cue, so it
                // never covers the cost below.
                Image(systemName: hover ? "plus.circle.fill" : "clock")
                    .font(hover ? .body : .caption)
                    .foregroundStyle(hover ? AnyShapeStyle(ProjectPalette.color(for: path)) : AnyShapeStyle(.tertiary))
                    .opacity(hover || !pinned ? 1 : 0)
                    .frame(width: 16, height: 16)
                    .help(hover ? "New session" : "Recently active")
            }
            HStack(spacing: 6) {
                BranchLabel(branch: stats?.branch)
                if stats?.branch != nil { Text("·").foregroundStyle(.tertiary) }
                Text("\(stats?.sessionCount ?? 0) session\(stats?.sessionCount == 1 ? "" : "s")").fixedSize()
                Spacer()
                if let c = stats?.totalCost { CostText(usd: c).fixedSize() } else { ProgressView().controlSize(.mini) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .card(hovering: hover)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { h in withAnimation(.snappy(duration: 0.15)) { hover = h } }
        .onTapGesture { model.newSession(in: path) }
        .help("Start a new Claude session in \(projectName(path))")
        .contextMenu {
            Button("New Session") { model.newSession(in: path) }
            Button("Show Sessions") { model.selection = .project(path) }
            Button("Launch Settings…") { model.presetTarget = path }
            Divider()
            if pinned { Button("Remove from Sidebar") { model.unpin(path) } } else { Button("Pin to Sidebar") { model.pin(path) } }
        }
    }
}

// MARK: Recents

private struct RecentSessions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Recent Sessions")
            VStack(spacing: 0) {
                ForEach(Array(model.snapshot.recents.prefix(12).enumerated()), id: \.element.id) { i, m in
                    if i > 0 { Divider().padding(.leading, 14) }
                    SessionRow(meta: m, branch: model.snapshot.stats[m.projectPath]?.branch, hosted: model.isHosted(m.id))
                        .onTapGesture { model.open(sessionID: m.id, project: m.projectPath, title: m.title) }
                        .help("Resume this session")
                }
            }
            .padding(4)
            .card()
        }
    }
}

// MARK: Onboarding / empty

private struct InstallClaudeBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Claude Code isn’t installed").font(.headline)
                Text("rune drives the official `claude` command-line tool. Install it once and every session you start here will use it.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let installer = model.installerSession {
                        Button {
                            model.selection = .session(installer.id)
                        } label: {
                            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Installing — Show Progress") }
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Install Claude Code…") { model.installClaude() }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Check Again") {
                        DispatchQueue.global().async {
                            let p = ClaudeCLI.locate(refresh: true)
                            DispatchQueue.main.async { model.claudePath = p }
                        }
                    }
                    Link("Learn more", destination: URL(string: "https://docs.anthropic.com/en/docs/claude-code")!)
                        .padding(.leading, 6)
                }
                .padding(.top, 4)
                Text("Downloads Claude Code from Anthropic’s release server and checks it before setting it up. Interrupted downloads resume.")
                    .font(.caption).foregroundStyle(.tertiary).textSelection(.enabled)
            }
        }
        .padding(16)
        .card()
    }
}

private struct EmptyWelcome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Welcome to rune", systemImage: "sparkles.rectangle.stack")
        } description: {
            Text("Add a project folder to start a Claude session. Projects you’ve used with Claude recently show up automatically.")
        } actions: {
            Button("Add Project Folder…") { model.addProjectViaPanel() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

private struct Footer: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let n = model.railProjects.count
        let s = model.railProjects.reduce(0) { $0 + (model.snapshot.stats[$1]?.sessionCount ?? 0) }
        HStack(spacing: 6) {
            Text("rune").font(.system(.caption, design: .monospaced).weight(.bold))
            Text("· \(n) project\(n == 1 ? "" : "s") · \(s) session\(s == 1 ? "" : "s") tracked · costs are estimates")
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 8)
    }
}
