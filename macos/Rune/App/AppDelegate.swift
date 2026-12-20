import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!
    private var windowController: MainWindowController?
    private let statusItem = StatusItemController()
    private var appearanceObserver: NSKeyValueObservation?

    static var mainWindow: NSWindow? { shared?.windowController?.window }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        // Unit tests host the app; don't build UI or start watchers for them.
        if NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        Self.applyAppearance()
        Notifier.shared.setUp()
        let model = AppModel.shared
        model.onSnapshot.append { [weak self] in self?.syncSystemChrome() }
        model.start()
        Self.showMainWindow()
        observeChanges { [weak self] in
            _ = AppModel.shared.waitingCount
            _ = AppModel.shared.config.settings
            self?.syncSystemChrome()
        }
        // Follow light/dark switches for terminals set to "Match Appearance".
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.applyTerminalAppearance() } }
        }
    }

    private func syncSystemChrome() {
        let model = AppModel.shared
        statusItem.sync()
        let w = model.waitingCount
        NSApp.dockTile.badgeLabel = (model.config.settings.showDockBadge ?? true) && w > 0 ? "\(w)" : nil
    }

    static func showMainWindow() {
        guard let d = shared else { return }
        if d.windowController == nil { d.windowController = MainWindowController() }
        d.windowController?.showWindow(nil)
        d.windowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    static func openSettings(tab: SettingsTab? = nil) {
        if let tab { SettingsRouter.shared.tab = tab }
        NSApp.activate()
        // The SwiftUI Settings scene responds to this standard action.
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    static func applyAppearance() {
        switch AppModel.shared.config.settings.appearance ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func sendFind(_ action: NSFindPanelAction) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        if let v = AppModel.shared.selectedSession?.view {
            v.performFindPanelAction(item)
        } else {
            NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: item)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.showMainWindow() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar so sessions and notifications continue.
        !(AppModel.shared.config.settings.showMenuBarItem ?? true) && AppModel.shared.sessions.allSatisfy { !$0.isRunning }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = AppModel.shared
        let running = model.sessions.filter(\.isRunning)
        let working = running.filter { $0.need == .working }
        guard (model.config.settings.confirmQuitWithRunning ?? true), !running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = working.isEmpty ? "Quit rune?" : "Quit rune while Claude is working?"
        alert.informativeText = working.isEmpty
            ? "\(running.count) session\(running.count == 1 ? " is" : "s are") open. They'll reopen and resume when you launch rune again."
            : "\(working.count) session\(working.count == 1 ? " is" : "s are") mid-task and will be stopped. Open sessions reopen and resume next time."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Don’t ask again"
        let r = alert.runModal()
        if alert.suppressionButton?.state == .on { model.updateSettings { $0.confirmQuitWithRunning = false } }
        return r == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        let model = AppModel.shared
        model.save()
        for s in model.sessions { s.terminate() }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let model = AppModel.shared
        for e in model.queue.filter({ $0.need.isWaiting }).prefix(8) {
            let it = ClosureMenuItem(title: e.title, symbol: nil) {
                AppDelegate.showMainWindow()
                model.open(sessionID: e.sessionID, project: e.projectPath, title: e.title)
            }
            it.image = StatusItemController.dot(e.need)
            menu.addItem(it)
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(ClosureMenuItem(title: "New Session", symbol: "plus") { AppDelegate.showMainWindow(); model.newSession() })
        menu.addItem(ClosureMenuItem(title: "Mission Control", symbol: "square.grid.2x2") { AppDelegate.showMainWindow(); model.selection = .home })
        return menu
    }
}
