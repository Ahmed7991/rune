import AppKit
import SwiftUI
import Observation

/// Re-runs `body` whenever any observable state it reads changes.
@MainActor
func observeChanges(_ body: @escaping @MainActor () -> Void) {
    withObservationTracking {
        body()
    } onChange: {
        DispatchQueue.main.async { MainActor.assumeIsolated { observeChanges(body) } }
    }
}

/// ⌘W closes the selected session (like a tab) before it closes the window.
final class MainWindow: NSWindow {
    override func performClose(_ sender: Any?) {
        let model = AppModel.shared
        guard let s = model.selectedSession else { super.performClose(sender); return }
        guard s.isRunning, s.need == .working else { model.closeSession(s.id); return }
        let alert = NSAlert()
        alert.messageText = "Close “\(s.displayTitle)”?"
        alert.informativeText = "Claude is still working in this session. Closing it stops the process; you can resume the conversation later."
        alert.addButton(withTitle: "Close Session")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        alert.beginSheetModal(for: self) { r in
            if r == .alertFirstButtonReturn { model.closeSession(s.id) }
        }
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private let model = AppModel.shared
    private let split = NSSplitViewController()
    private var needsYouItem: NSToolbarItem?
    private var popover: NSPopover?

    private enum ItemID {
        static let needsYou = NSToolbarItem.Identifier("rune.needsYou")
        static let newSession = NSToolbarItem.Identifier("rune.newSession")
        static let search = NSToolbarItem.Identifier("rune.search")
        static let reveal = NSToolbarItem.Identifier("rune.reveal")
    }

    init() {
        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.title = "rune"
        window.minSize = NSSize(width: 820, height: 520)
        window.titlebarSeparatorStyle = .automatic
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self

        let sidebar = NSHostingController(rootView: SidebarView().environment(model))
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 360
        sidebarItem.canCollapse = true
        let content = NSHostingController(rootView: ContentView().environment(model))
        content.sizingOptions = []
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.titlebarSeparatorStyle = .automatic
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        split.splitView.autosaveName = "rune.split"
        window.contentViewController = split

        let toolbar = NSToolbar(identifier: "rune.main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        window.setContentSize(NSSize(width: 1240, height: 800))
        window.center()
        window.setFrameAutosaveName("rune.main")

        observeChanges { [weak self] in self?.syncChrome() }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Title, subtitle, badge

    private func syncChrome() {
        guard let window else { return }
        let waiting = model.waitingCount
        switch model.selection {
        case .home:
            window.title = "Mission Control"
            let k = model.workingCount
            window.subtitle = waiting > 0 ? "\(waiting) waiting on you" + (k > 0 ? " · \(k) working" : "")
                : k > 0 ? "\(k) working" : "All quiet"
        case .project(let p):
            window.title = projectName(p)
            window.subtitle = abbreviateHome(p)
        case .session(let id):
            if let s = model.session(id) {
                window.title = s.displayTitle
                var parts = [projectName(s.projectPath)]
                if let b = model.snapshot.stats[normalizeProjectPath(s.projectPath)]?.branch { parts.append(b) }
                if let n = s.need { parts.append(n.title) } else if !s.isRunning { parts.append(s.started ? "Ended" : "Not started") }
                window.subtitle = parts.joined(separator: " · ")
                window.representedURL = URL(fileURLWithPath: s.projectPath)
            }
        }
        if case .session = model.selection {} else { window.representedURL = nil }
        needsYouItem?.badge = waiting > 0 ? .count(waiting) : nil
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, ItemID.needsYou, ItemID.newSession, ItemID.search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [ItemID.reveal, .space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case ItemID.needsYou:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Needs You"
            item.paletteLabel = "Needs You"
            item.toolTip = "Live sessions across all projects that need you"
            item.image = NSImage(systemSymbolName: "bell", accessibilityDescription: "Needs You")
            item.target = self
            item.action = #selector(showNeedsYou(_:))
            item.isBordered = true
            needsYouItem = item
            return item
        case ItemID.newSession:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = "New Session"
            item.paletteLabel = "New Session"
            item.toolTip = "New Claude session in the current project (⌘T)"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Session")
            item.target = self
            item.action = #selector(newSession(_:))
            item.showsIndicator = true
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            return item
        case ItemID.search:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Go To"
            item.paletteLabel = "Go To Project or Session"
            item.toolTip = "Jump to a project or session (⌘K)"
            item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Go To")
            item.target = self
            item.action = #selector(openSwitcher(_:))
            item.isBordered = true
            return item
        case ItemID.reveal:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Reveal in Finder"
            item.paletteLabel = "Reveal Project in Finder"
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Reveal")
            item.target = self
            item.action = #selector(revealProject(_:))
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    @objc func newSession(_ sender: Any?) { model.newSession() }
    @objc func openSwitcher(_ sender: Any?) { QuickSwitcher.shared.toggle(over: window) }
    @objc func revealProject(_ sender: Any?) {
        if let p = model.currentProject { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p) }
    }

    @objc func showNeedsYou(_ sender: Any?) {
        if let popover, popover.isShown { popover.close(); return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = NSHostingController(rootView: NeedsYouPopover(close: { [weak pop] in pop?.close() }).environment(model))
        if let item = needsYouItem, window?.toolbar?.items.contains(item) == true, window?.toolbar?.isVisible == true {
            pop.show(relativeTo: item)
        } else if let v = window?.contentView {
            pop.show(relativeTo: NSRect(x: v.bounds.maxX - 120, y: v.bounds.maxY - 4, width: 1, height: 1), of: v, preferredEdge: .minY)
        }
        popover = pop
    }

    func windowWillClose(_ notification: Notification) { model.save() }
}

extension MainWindowController: NSMenuDelegate {
    /// The New Session ▾ menu: playbooks for the current project, then other projects.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let project = model.currentProject
        if let project {
            let header = NSMenuItem(title: "In \(projectName(project))", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(ClosureMenuItem(title: "Blank Session", symbol: "plus") { [weak self] in self?.model.newSession(in: project) })
            for pb in model.config.playbooks {
                menu.addItem(ClosureMenuItem(title: pb.name, symbol: "text.badge.star") { [weak self] in
                    self?.model.newSession(in: project, seed: pb.prompt)
                })
            }
            if model.config.playbooks.isEmpty {
                let none = NSMenuItem(title: "No playbooks yet", action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
            menu.addItem(.separator())
        }
        let others = model.railProjects.filter { $0 != project }
        if !others.isEmpty {
            let sub = NSMenu()
            for p in others {
                let item = ClosureMenuItem(title: projectName(p), symbol: nil) { [weak self] in self?.model.newSession(in: p) }
                item.image = swatchImage(for: p)
                sub.addItem(item)
            }
            let item = NSMenuItem(title: "In Another Project", action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(ClosureMenuItem(title: "Manage Playbooks…", symbol: "gearshape") { AppDelegate.openSettings(tab: .playbooks) })
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, symbol: String?, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

func swatchImage(for project: String, size: CGFloat = 10) -> NSImage {
    let color = ProjectPalette.nsColor(for: project)
    let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
        color.setFill()
        NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: size * 0.3, yRadius: size * 0.3).fill()
        return true
    }
    return img
}
