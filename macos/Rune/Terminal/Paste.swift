import AppKit

/// Smart paste / drop: files become quoted paths in the prompt; a raw image is
/// saved to a private PNG first and its path is fed. Claude Code attaches a file
/// whose quoted path appears in the input.
enum SmartPaste {
    static let maxAge: TimeInterval = 7 * 86_400

    static var pastesDir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("rune/pastes", isDirectory: true)
    }

    /// Single-quote paths, space-separated, trailing space. nil if any path
    /// contains a control character (must never reach the PTY).
    static func feed(for paths: [String]) -> String? {
        guard !paths.isEmpty else { return nil }
        var parts: [String] = []
        for p in paths {
            if p.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return nil }
            parts.append("'\(p)'")
        }
        return parts.joined(separator: " ") + " "
    }

    enum Content { case text(String), paths([String]), none }

    /// Read a pasteboard: files first (better than a re-encoded image), then images, then text.
    static func read(_ pb: NSPasteboard) -> Content {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .paths(urls.map(\.path))
        }
        let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")]
        if pb.availableType(from: imageTypes) != nil, pb.string(forType: .string) == nil,
           let image = NSImage(pasteboard: pb), let path = try? savePNG(image) {
            return .paths([path])
        }
        if let s = pb.string(forType: .string) { return .text(s) }
        return .none
    }

    static func savePNG(_ image: NSImage) throws -> String {
        let dir = pastesDir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        var seq = 0
        while seq < 10_000 {
            let name = seq >= 2 ? "paste-\(stamp)-\(seq).png" : "paste-\(stamp).png"
            let url = dir.appendingPathComponent(name)
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            if fd >= 0 {
                let ok = png.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
                close(fd)
                if !ok { throw CocoaError(.fileWriteUnknown) }
                return url.path
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            seq = seq == 0 ? 2 : seq + 1
        }
        throw CocoaError(.fileWriteUnknown)
    }

    static func pruneStale() {
        let dir = pastesDir
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let now = Date()
        for n in names where n.hasPrefix("paste-") && n.hasSuffix(".png") {
            let url = dir.appendingPathComponent(n)
            if let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               now.timeIntervalSince(mod) > maxAge {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
