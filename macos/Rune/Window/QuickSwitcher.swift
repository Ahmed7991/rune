import AppKit
import SwiftUI

/// ⌘K: a Spotlight-style panel to jump to any session, project or command.
@MainActor
final class QuickSwitcher: NSObject, NSWindowDelegate {
    static let shared = QuickSwitcher()
    private var panel: SwitcherPanel?

    final class SwitcherPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { close() }
    }

    func toggle(over parent: NSWindow?) {
        if let panel, panel.isVisible { panel.close(); return }
        show(over: parent)
    }

    func show(over parent: NSWindow?) {
        let p = SwitcherPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
                              styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.level = .floating
        p.hidesOnDeactivate = true
        p.isReleasedWhenClosed = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.delegate = self
        let host = NSHostingView(rootView: QuickSwitcherView(close: { [weak p] in p?.close() })
            .environment(AppModel.shared))
        p.contentView = host
        if let parent {
            let f = parent.frame
            p.setFrameOrigin(NSPoint(x: f.midX - 310, y: f.maxY - 140 - 420))
        } else {
            p.center()
        }
        panel = p
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
    }

    /// Light dismiss: clicking elsewhere in rune closes it; switching apps just
    /// hides it with the app (hidesOnDeactivate).
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            if NSApp.isActive { self?.panel?.close() }
        }
    }
}

struct SwitcherItem: Identifiable {
    enum Kind: String { case session = "Open Sessions", project = "Projects", recent = "Recent Sessions", command = "Commands" }
    var id: String
    var kind: Kind
    var title: String
    var subtitle: String
    var symbol: String
    var project: String?
    var need: Need?
    var haystack: String
    var action: @MainActor () -> Void
}

struct QuickSwitcherView: View {
    @Environment(AppModel.self) private var model
    var close: () -> Void
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    var items: [SwitcherItem] {
        var out: [SwitcherItem] = []
        let m = model
        for s in m.sessions {
            out.append(.init(id: "s:" + s.id, kind: .session, title: s.displayTitle, subtitle: projectName(s.projectPath) + (s.need.map { " · " + $0.title } ?? ""),
                             symbol: "terminal", project: s.projectPath, need: s.need, haystack: s.displayTitle + " " + projectName(s.projectPath),
                             action: { m.selection = .session(s.id) }))
        }
        for p in m.railProjects {
            out.append(.init(id: "p:" + p, kind: .project, title: projectName(p), subtitle: "New session · " + abbreviateHome(p),
                             symbol: "plus.square", project: p, haystack: projectName(p) + " " + p,
                             action: { m.newSession(in: p) }))
        }
        let hosted = Set(m.sessions.map(\.id))
        for r in m.snapshot.recents where !hosted.contains(r.id) {
            out.append(.init(id: "r:" + r.id, kind: .recent, title: r.title,
                             subtitle: "\(projectName(r.projectPath)) · \(relativeTime(r.modified)) · \(r.promptCount) prompt\(r.promptCount == 1 ? "" : "s") · ~\(Cost.formatUSD(r.costUSD))",
                             symbol: "clock.arrow.circlepath", project: r.projectPath, haystack: r.title + " " + projectName(r.projectPath),
                             action: { m.open(sessionID: r.id, project: r.projectPath, title: r.title) }))
        }
        out.append(.init(id: "c:home", kind: .command, title: "Mission Control", subtitle: "The cross-project overview", symbol: "square.grid.2x2",
                         haystack: "mission control home dashboard", action: { m.selection = .home }))
        out.append(.init(id: "c:add", kind: .command, title: "Add Project Folder…", subtitle: "Pin a folder to the sidebar", symbol: "folder.badge.plus",
                         haystack: "add project folder pin", action: { m.addProjectViaPanel() }))
        out.append(.init(id: "c:settings", kind: .command, title: "Settings…", subtitle: "Appearance, terminal, notifications, Claude integration", symbol: "gearshape",
                         haystack: "settings preferences", action: { AppDelegate.openSettings() }))
        for pb in m.config.playbooks {
            if let p = m.currentProject {
                out.append(.init(id: "pb:" + pb.name, kind: .command, title: "Playbook: \(pb.name)", subtitle: "New session in \(projectName(p))", symbol: "text.badge.star",
                                 project: p, haystack: "playbook " + pb.name, action: { m.newSession(in: p, seed: pb.prompt) }))
            }
        }
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return out }
        return out.compactMap { i in Fuzzy.score(q, i.haystack).map { (i, $0) } }
            .enumerated().sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }.map(\.element.0)
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(.secondary)
                TextField("Jump to a session, project or command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title2)
                    .focused($focused)
                    .onSubmit { activate(list) }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if list.isEmpty {
                            Text("No matches").foregroundStyle(.secondary).padding(16)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                            if query.isEmpty && (i == 0 || list[i - 1].kind != item.kind) {
                                Text(item.kind.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 12).padding(.top, i == 0 ? 4 : 10).padding(.bottom, 2)
                            }
                            row(item, selected: i == selected)
                                .id(i)
                                .onTapGesture { selected = i; activate(list) }
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selected) { _, n in withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(n) } }
            }
        }
        .frame(width: 620, height: 420)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { focused = true }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) { selected = min(selected + 1, max(list.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    @ViewBuilder func row(_ item: SwitcherItem, selected: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill((item.project.map(ProjectPalette.color(for:)) ?? .secondary).opacity(0.18))
                Image(systemName: item.symbol).foregroundStyle(item.project.map(ProjectPalette.color(for:)) ?? .secondary)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                Text(item.subtitle).font(.caption).foregroundStyle(selected ? .white.opacity(0.8) : .secondary).lineLimit(1)
            }
            Spacer()
            if let n = item.need { StatusDot(need: n) }
            if selected { Text("↩").font(.caption).foregroundStyle(.white.opacity(0.8)) }
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    func activate(_ list: [SwitcherItem]) {
        guard list.indices.contains(selected) else { return }
        let item = list[selected]
        close()
        AppDelegate.showMainWindow()
        item.action()
    }
}
