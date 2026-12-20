import AppKit

/// rune in the menu bar: a live count of agents that want you, and a menu to
/// jump straight to them — available even with the main window closed.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private var item: NSStatusItem?
    private let model = AppModel.shared

    func sync() {
        let want = model.config.settings.showMenuBarItem ?? true
        if want && item == nil {
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            it.button?.image = RuneGlyph.menuBarImage()
            it.button?.imagePosition = .imageLeading
            it.button?.toolTip = "rune — Claude sessions"
            let menu = NSMenu()
            menu.delegate = self
            it.menu = menu
            item = it
        } else if !want, let it = item {
            NSStatusBar.system.removeStatusItem(it)
            item = nil
        }
        guard let button = item?.button else { return }
        let w = model.waitingCount
        button.title = w > 0 ? " \(w)" : ""
        button.contentTintColor = model.blockedCount > 0 ? NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1) : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let q = model.queue
        let header = NSMenuItem(title: q.isEmpty ? "No Claude sessions running"
                                : "\(model.waitingCount) waiting · \(model.workingCount) working", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for e in q.prefix(12) {
            let hosted = model.isHosted(e.sessionID)
            let item = ClosureMenuItem(title: e.title, symbol: nil) { [weak self] in
                AppDelegate.showMainWindow()
                self?.model.open(sessionID: e.sessionID, project: e.projectPath, title: e.title)
            }
            item.image = Self.dot(e.need)
            let sub = "\(projectName(e.projectPath)) · \(e.need.title)" + (hosted ? "" : " · elsewhere")
            item.subtitle = sub
            item.isEnabled = model.canAttach(e)
            if hosted && e.need == .blocked {
                let s = NSMenu()
                s.addItem(ClosureMenuItem(title: "Approve Once", symbol: "checkmark") { [weak self] in
                    _ = self?.model.answerPermission(e.sessionID, approve: true, focus: false)
                })
                s.addItem(ClosureMenuItem(title: "Deny", symbol: "xmark") { [weak self] in
                    _ = self?.model.answerPermission(e.sessionID, approve: false, focus: false)
                })
                s.addItem(.separator())
                s.addItem(ClosureMenuItem(title: "Open", symbol: "terminal") { [weak self] in
                    AppDelegate.showMainWindow()
                    self?.model.selection = .session(e.sessionID)
                })
                item.submenu = s
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let newMenu = NSMenu()
        for p in model.railProjects {
            let it = ClosureMenuItem(title: projectName(p), symbol: nil) { [weak self] in
                AppDelegate.showMainWindow()
                self?.model.newSession(in: p)
            }
            it.image = swatchImage(for: p)
            newMenu.addItem(it)
        }
        let newItem = NSMenuItem(title: "New Session", action: nil, keyEquivalent: "")
        newItem.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newItem.submenu = newMenu
        newItem.isEnabled = !model.railProjects.isEmpty
        menu.addItem(newItem)
        menu.addItem(ClosureMenuItem(title: "Open Mission Control", symbol: "square.grid.2x2") { [weak self] in
            AppDelegate.showMainWindow()
            self?.model.selection = .home
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Settings…", symbol: "gearshape") { AppDelegate.openSettings() })
        menu.addItem(ClosureMenuItem(title: "Quit rune", symbol: nil, key: "q") { NSApp.terminate(nil) })
    }

    static func dot(_ need: Need) -> NSImage {
        let color: NSColor = NSColor(need.color)
        return NSImage(size: NSSize(width: 9, height: 9), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }
}

/// The Raidō rune (ᚱ) mark, drawn from the same strokes as the app icon.
enum RuneGlyph {
    /// Stroke path in a 256×256 design space (y down), from packaging/…svg.
    static func path(in rect: NSRect) -> NSBezierPath {
        let s = min(rect.width, rect.height) / 160
        let ox = rect.midX - 125 * s, oy = rect.midY + 128 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: ox + x * s, y: oy - y * s) }
        let path = NSBezierPath()
        path.move(to: p(92, 56)); path.line(to: p(92, 200))
        path.move(to: p(92, 56)); path.line(to: p(150, 72)); path.line(to: p(154, 104)); path.line(to: p(92, 118))
        path.move(to: p(92, 118)); path.line(to: p(158, 200))
        path.lineJoinStyle = .miter
        path.lineCapStyle = .square
        return path
    }

    static func menuBarImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let path = path(in: r.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2.0
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "rune"
        return img
    }
}
