import SwiftUI

struct ProjectView: View {
    @Environment(AppModel.self) private var model
    let path: String
    @State private var filter = ""

    var sessions: [SessionMeta] {
        let all = model.snapshot.projectSessions[path] ?? []
        let q = filter.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.compactMap { m in Fuzzy.score(q, m.title).map { (m, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    var body: some View {
        let stats = model.snapshot.stats[path]
        let preset = model.config.preset(for: path)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 14) {
                    Swatch(project: path, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(projectName(path)).font(.system(size: 26, weight: .bold, design: .rounded))
                        Text(abbreviateHome(path)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        model.newSession(in: path)
                    } label: {
                        Label("New Session", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }

                HStack(spacing: 10) {
                    StatTile(title: "Sessions", value: "\(stats?.sessionCount ?? 0)", symbol: "text.bubble")
                    StatTile(title: "Estimated cost", value: stats.map { "~" + Cost.formatUSD($0.totalCost) } ?? "…", symbol: "dollarsign.circle")
                    StatTile(title: "Branch", value: stats?.branch ?? "—", symbol: "arrow.triangle.branch")
                    StatTile(title: "Launches with",
                             value: [preset.model?.capitalized, preset.permissionMode.map(Self.permLabel)].compactMap { $0 }.joined(separator: " · ").ifEmpty("Defaults"),
                             symbol: "slider.horizontal.3", action: { model.presetTarget = path })
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionHeader(title: "Sessions", trailing: sessions.count >= DataEngine.maxSessionsPerProject ? "\(sessions.count) most recent" : nil)
                        TextField("Filter", text: $filter).textFieldStyle(.roundedBorder).frame(width: 200)
                    }
                    if sessions.isEmpty {
                        Text(filter.isEmpty ? "No past sessions in this project yet — start one above." : "No matches.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 80)
                            .card()
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(sessions.enumerated()), id: \.element.id) { i, m in
                                if i > 0 { Divider().padding(.leading, 14) }
                                SessionRow(meta: m, branch: nil, showProject: false, hosted: model.isHosted(m.id))
                                    .onTapGesture { model.open(sessionID: m.id, project: path, title: m.title) }
                                    .contextMenu {
                                        Button("Resume") { model.open(sessionID: m.id, project: path, title: m.title) }
                                        Button("Copy Session ID") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(m.id, forType: .string)
                                        }
                                        Button("Reveal Transcript in Finder") {
                                            NSWorkspace.shared.activateFileViewerSelecting([Paths.transcript(project: path, session: m.id)])
                                        }
                                    }
                            }
                        }
                        .padding(4)
                        .card()
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 28)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(.background)
        .overlay {
            if model.snapshot.projectSessions[path] == nil { ProgressView() }
        }
    }

    static func permLabel(_ p: String) -> String {
        switch p {
        case "acceptEdits": return "Accept edits"
        case "plan": return "Plan first"
        case "bypassPermissions": return "Bypass checks"
        default: return p
        }
    }
}

private struct StatTile: View {
    var title: String
    var value: String
    var symbol: String
    var action: (() -> Void)? = nil
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if action != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .card(hovering: hover && action != nil)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { action?() }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
