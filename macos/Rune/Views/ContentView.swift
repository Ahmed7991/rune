import SwiftUI
import AppKit

/// The detail side of the split view: dashboard, a project page, or a terminal.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.selection {
            case .home:
                DashboardView()
            case .project(let p):
                ProjectView(path: p)
            case .session(let id):
                if let s = model.session(id) {
                    SessionPane(session: s)
                } else {
                    DashboardView()
                }
            }
        }
        .frame(minWidth: 560, minHeight: 360)
        .sheet(item: $model.replyTarget) { t in ReplySheet(target: t) }
        .sheet(item: Binding(get: { model.presetTarget.map(IdentifiedPath.init) },
                             set: { model.presetTarget = $0?.id })) { p in LaunchSettingsSheet(path: p.id) }
    }
}

struct IdentifiedPath: Identifiable { var id: String }

/// A terminal plus a slim banner when the session needs an answer.
struct SessionPane: View {
    @Environment(AppModel.self) private var model
    let session: HostedSession

    var body: some View {
        VStack(spacing: 0) {
            if session.need == .blocked, let prompt = session.hint {
                PermissionBanner(session: session, prompt: prompt)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            TerminalHost(session: session, focusToken: model.focusToken)
                .background(Color(nsColor: model.terminalAppearance.background))
        }
        .animation(.snappy, value: session.need == .blocked)
    }
}

private struct PermissionBanner: View {
    @Environment(AppModel.self) private var model
    let session: HostedSession
    let prompt: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.fill").foregroundStyle(Need.blocked.color)
            Text(prompt).lineLimit(1).truncationMode(.tail)
            Spacer()
            Button("Deny") { model.answerPermission(session.id, approve: false) }
            Button("Approve Once") { model.answerPermission(session.id, approve: true) }
                .buttonStyle(.borderedProminent).tint(Need.working.color)
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Need.blocked.color.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
        .help("Approve answers “Yes” for this action only (⌘↩). Deny sends Esc (⌘⎋).")
    }
}

/// Hosts the session's long-lived terminal NSView. The view is owned by the
/// session, so switching away and back keeps its scrollback and process.
struct TerminalHost: NSViewRepresentable {
    let session: HostedSession
    let focusToken: Int

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    final class Coordinator { var token = -1 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func updateNSView(_ container: NSView, context: Context) {
        if session.view.superview !== container { attach(to: container) }
        guard context.coordinator.token != focusToken else { return }
        context.coordinator.token = focusToken
        DispatchQueue.main.async {
            if let w = container.window, w.firstResponder !== session.view { w.makeFirstResponder(session.view) }
        }
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let v = session.view!
        v.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            v.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            v.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
            v.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}
