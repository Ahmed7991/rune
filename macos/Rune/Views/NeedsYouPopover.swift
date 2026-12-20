import SwiftUI

/// The toolbar bell's popover: every live session, most urgent first.
struct NeedsYouPopover: View {
    @Environment(AppModel.self) private var model
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Needs You").font(.headline)
                Text(model.queue.isEmpty ? "No Claude sessions are running right now."
                     : "\(model.waitingCount) waiting on you · \(model.workingCount) working · all projects")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
            Divider()
            if model.queue.isEmpty {
                Text("Start a session, or run `claude` anywhere — it’ll show up here.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(14)
            } else {
                let rows = VStack(spacing: 0) {
                    ForEach(model.queue) { e in QueueRow(entry: e, close: close) }
                }
                .padding(6)
                if model.queue.count <= 7 { rows } else { ScrollView { rows }.frame(height: 420) }
            }
        }
        .frame(width: 400)
    }
}

private struct QueueRow: View {
    @Environment(AppModel.self) private var model
    let entry: QueueEntry
    var close: () -> Void
    @State private var hover = false

    var body: some View {
        let hosted = model.isHosted(entry.sessionID)
        let attachable = model.canAttach(entry)
        HStack(alignment: .top, spacing: 10) {
            StatusDot(need: entry.need).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).lineLimit(1).foregroundStyle(attachable ? .primary : .secondary)
                HStack(spacing: 4) {
                    Swatch(project: entry.projectPath, size: 6)
                    Text([projectName(entry.projectPath), entry.need.title, relativeTime(ms: entry.updatedAt),
                          "~" + Cost.formatUSD(entry.costUSD), hosted ? nil : "elsewhere"]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .lineLimit(1)
                }
                .font(.caption).foregroundStyle(.secondary)
                if let h = entry.hint { Text("↳ " + h).font(.caption).italic().foregroundStyle(.tertiary).lineLimit(1) }
            }
            Spacer()
        }
        .padding(8)
        .background(hover && attachable ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            guard attachable else { return }
            model.open(sessionID: entry.sessionID, project: entry.projectPath, title: entry.title)
            close()
        }
        .help(hosted ? "Open in rune" : attachable ? "Running elsewhere — opens a second view here."
              : entry.entrypoint == "claude-desktop" ? "This session lives in the Claude app — answer it there."
              : "Mid-turn elsewhere — rune can’t attach to a session it didn’t start.")
    }
}
