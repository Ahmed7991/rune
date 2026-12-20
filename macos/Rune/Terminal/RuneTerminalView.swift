import AppKit
import SwiftTerm

/// SwiftTerm's local-process view, made a good Mac citizen: content-aware
/// paste (⌘V), drag-and-drop of files from Finder, and a context menu.
final class RuneTerminalView: LocalProcessTerminalView {
    weak var session: HostedSession?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        try? setUseMetal(true)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Paste

    @objc override func paste(_ sender: Any) {
        switch SmartPaste.read(.general) {
        case .paths(let paths):
            feedPaths(paths)
        case .text, .none:
            super.paste(sender)
        }
    }

    private func feedPaths(_ paths: [String]) {
        guard let text = SmartPaste.feed(for: paths) else { NSSound.beep(); return }
        let bracketed = terminalInputStateSnapshot()?.bracketedPasteMode ?? false
        if bracketed {
            send(Array("\u{1b}[200~".utf8) + Array(text.utf8) + Array("\u{1b}[201~".utf8))
        } else {
            send(txt: text)
        }
    }

    // MARK: Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        return pb.availableType(from: [.fileURL, .png, .tiff]) != nil ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard case .paths(let paths) = SmartPaste.read(sender.draggingPasteboard) else { return false }
        feedPaths(paths)
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        m.addItem(withTitle: "Select All", action: #selector(selectAll(_:)), keyEquivalent: "")
        m.addItem(.separator())
        let find = m.addItem(withTitle: "Find…", action: #selector(performFindPanelAction(_:)), keyEquivalent: "")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        if let s = session {
            m.addItem(.separator())
            let reveal = m.addItem(withTitle: "Reveal \(projectName(s.projectPath)) in Finder", action: #selector(revealProject), keyEquivalent: "")
            reveal.target = self
        }
        return m
    }

    @objc private func revealProject() {
        guard let s = session else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.projectPath)
    }
}

extension SmartPaste.Content {
    var isPathsOrImage: Bool { if case .paths = self { return true }; return false }
}
