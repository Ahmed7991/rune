import SwiftUI

/// Per-project identity colour, derived from the path (FNV-1a) so it never
/// shifts when projects are reordered. Same hash and palette as the Linux build.
enum ProjectPalette {
    static let hex: [UInt32] = [
        0x36d3fa, 0xffb13b, 0x8ea2ff, 0x43e08a, 0xff7ea6,
        0xd6a25c, 0xc98cff, 0x5fd0e0, 0xf4845f, 0xb6d94c,
    ]

    static func index(for path: String) -> Int {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in path.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int(hash % UInt64(hex.count))
    }

    static func color(for path: String) -> Color {
        Color(hex: hex[index(for: normalizeProjectPath(path))])
    }

    static func nsColor(for path: String) -> NSColor {
        NSColor(Color(hex: hex[index(for: normalizeProjectPath(path))]))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

enum Git {
    /// The current branch (or short hash when detached), read straight from
    /// `.git/HEAD` — no subprocess. Follows linked-worktree `.git` files.
    static func currentBranch(_ project: String) -> String? {
        let git = URL(fileURLWithPath: project).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: git.path, isDirectory: &isDir) else { return nil }
        var head = git.appendingPathComponent("HEAD")
        if !isDir.boolValue {
            guard let text = try? String(contentsOf: git, encoding: .utf8),
                  let r = text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: "gitdir:") else { return nil }
            let dir = text.trimmingCharacters(in: .whitespacesAndNewlines)[r.upperBound...].trimmingCharacters(in: .whitespaces)
            head = URL(fileURLWithPath: dir, relativeTo: URL(fileURLWithPath: project)).appendingPathComponent("HEAD")
        }
        guard let text = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("ref:") {
            var name = t.dropFirst(4).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("refs/heads/") { name = String(name.dropFirst("refs/heads/".count)) }
            // ".invalid" is git's placeholder while a clone is still running.
            return name.isEmpty || name == ".invalid" ? nil : name
        }
        if t.count >= 7, t.allSatisfy(\.isHexDigit) { return String(t.prefix(7)) }
        return nil
    }
}

func projectName(_ path: String) -> String {
    let base = (path as NSString).lastPathComponent
    return base.isEmpty ? path : base
}

/// "just now", "5m ago", "3h ago", "2d ago", "4mo ago".
func relativeTime(_ date: Date, now: Date = Date()) -> String {
    let secs = max(0, Int(now.timeIntervalSince(date)))
    switch secs {
    case 0..<60: return "just now"
    case 60..<3600: return "\(secs / 60)m ago"
    case 3600..<86_400: return "\(secs / 3600)h ago"
    case 86_400..<2_592_000: return "\(secs / 86_400)d ago"
    default: return "\(secs / 2_592_000)mo ago"
    }
}

func relativeTime(ms: Int64) -> String {
    ms > 0 ? relativeTime(Date(timeIntervalSince1970: Double(ms) / 1000)) : ""
}

func abbreviateHome(_ path: String) -> String {
    let home = Paths.home.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
