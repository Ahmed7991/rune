import Foundation

/// The two opt-in, consent-gated edits rune can make to `~/.claude/settings.json`.
///
/// Safety contract (same as the Linux build):
///  * back up settings.json (timestamped, 0600, last 3 kept) before touching it;
///  * append-merge — never overwrite the user's own hooks / statusLine;
///  * reversible — uninstall removes exactly what rune added (identified by the
///    full path of rune's helper), restoring a canonical file byte-for-byte;
///  * refuse to write a file that doesn't parse or has the wrong shape;
///  * atomic, owner-only writes.
enum Installers {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var settingsPath: URL { Paths.settingsFile }

    // MARK: Shared plumbing

    /// Read and parse settings.json. Missing/empty → `{}`.
    static func loadSettings() throws -> (JSONValue, existing: String) {
        let existing = (try? String(contentsOf: settingsPath, encoding: .utf8)) ?? ""
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (.object([]), existing) }
        let root: JSONValue
        do { root = try JSONValue.parse(existing) } catch {
            throw Failure(message: "\(settingsPath.path) is not valid JSON (\(error)); not modifying it")
        }
        guard root.isObject else { throw Failure(message: "\(settingsPath.path) is not a JSON object; not modifying it") }
        return (root, existing)
    }

    @discardableResult
    static func backup(_ existing: String) throws -> URL? {
        guard !existing.isEmpty else { return nil }
        let url = settingsPath.deletingLastPathComponent().appendingPathComponent("settings.json.rune-bak.\(nowMillis())")
        do { try writePrivateAtomically(Data(existing.utf8), to: url) } catch {
            throw Failure(message: "back up settings.json: \(error.localizedDescription)")
        }
        pruneBackups()
        return url
    }

    static func pruneBackups(keep: Int = 3) {
        let dir = settingsPath.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let baks = names.filter { $0.hasPrefix("settings.json.rune-bak.") }.sorted()
        guard baks.count > keep else { return }
        for old in baks.prefix(baks.count - keep) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(old)) }
    }

    static func writeSettings(_ root: JSONValue) throws {
        try FileManager.default.createDirectory(at: Paths.claudeDir, withIntermediateDirectories: true)
        do { try writePrivateAtomically(Data((root.pretty() + "\n").utf8), to: settingsPath) } catch {
            throw Failure(message: "write settings.json: \(error.localizedDescription)")
        }
    }

    /// Copy the bundled `rune-helper` to `~/.claude/rune-hooks/rune-helper`, so the
    /// hooks keep working if Rune.app is moved or renamed.
    static func installHelper() throws {
        guard let src = Bundle.main.url(forAuxiliaryExecutable: "rune-helper") else {
            throw Failure(message: "rune-helper is missing from the app bundle")
        }
        try FileManager.default.createDirectory(at: Paths.hooksDir, withIntermediateDirectories: true)
        let data = try Data(contentsOf: src)
        try writePrivateAtomically(data, to: Paths.installedHelper)
        chmod(Paths.installedHelper.path, 0o700)
    }

    /// After an app update, refresh the installed helper if it's in use and stale.
    static func refreshHelperIfNeeded() {
        guard hooksInstalled() || statusLineInstalled(),
              let src = Bundle.main.url(forAuxiliaryExecutable: "rune-helper"),
              let a = try? Data(contentsOf: src) else { return }
        if (try? Data(contentsOf: Paths.installedHelper)) != a { try? installHelper() }
    }

    static var helperCommand: String { shellQuote(Paths.installedHelper.path) }

    // MARK: Exact awaiting-input hooks

    static let hookEvents: [(event: String, role: String)] = [
        ("Stop", "stop"), ("Notification", "notify"), ("UserPromptSubmit", "prompt"),
    ]

    static func commandIsRune(_ hook: JSONValue, marker: String) -> Bool {
        hook["command"]?.stringValue?.contains(marker) ?? false
    }

    static func entryHasRune(_ entry: JSONValue, marker: String) -> Bool {
        entry["hooks"]?.arrayValue?.contains { commandIsRune($0, marker: marker) } ?? false
    }

    static func hasRuneHooks(_ root: JSONValue, marker: String) -> Bool {
        guard let pairs = root["hooks"]?.objectPairs else { return false }
        return pairs.contains { $0.1.arrayValue?.contains { entryHasRune($0, marker: marker) } ?? false }
    }

    static func hooksInstalled() -> Bool {
        guard let (root, _) = try? loadSettings() else { return false }
        return hasRuneHooks(root, marker: Paths.installedHelper.path)
    }

    static func mergeRuneHooks(_ root: inout JSONValue, helper: String) {
        var hooks = root["hooks"] ?? .object([])
        guard hooks.isObject else { return }
        for (event, role) in hookEvents {
            var arr = hooks[event] ?? .array([])
            guard case var .array(items) = arr else { continue }
            if items.contains(where: { entryHasRune($0, marker: helper) }) { continue }
            items.append(.object([("hooks", .array([.object([
                ("type", .string("command")),
                ("command", .string("\(shellQuote(helper)) hook \(role)")),
                ("timeout", .number("5")),
            ])]))]))
            arr = .array(items)
            hooks[event] = arr
        }
        root["hooks"] = hooks
    }

    static func removeRuneHooks(_ root: inout JSONValue, marker: String) {
        guard var pairs = root["hooks"]?.objectPairs else { return }
        pairs = pairs.compactMap { event, value in
            guard case let .array(entries) = value else { return (event, value) }
            let kept: [JSONValue] = entries.compactMap { entry in
                guard case let .array(inner)? = entry["hooks"] else { return entry }
                let filtered = inner.filter { !commandIsRune($0, marker: marker) }
                if filtered.isEmpty { return nil }
                var e = entry
                e["hooks"] = .array(filtered)
                return e
            }
            return kept.isEmpty ? nil : (event, .array(kept))
        }
        root["hooks"] = pairs.isEmpty ? nil : .object(pairs)
    }

    /// Returns the backup's file name (nil when settings.json was newly created).
    @discardableResult
    static func installHooks() throws -> String? {
        try installHelper()
        try FileManager.default.createDirectory(at: Paths.stateDir, withIntermediateDirectories: true)
        var (root, existing) = try loadSettings()
        if let h = root["hooks"], !h.isObject {
            throw Failure(message: "\(settingsPath.path): \"hooks\" is not a JSON object; not modifying it")
        }
        let bak = try backup(existing)
        mergeRuneHooks(&root, helper: Paths.installedHelper.path)
        try writeSettings(root)
        return bak?.lastPathComponent
    }

    static func uninstallHooks() throws {
        let existing = (try? String(contentsOf: settingsPath, encoding: .utf8)) ?? ""
        if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var (root, _) = try loadSettings()
            removeRuneHooks(&root, marker: Paths.installedHelper.path)
            try writeSettings(root)
        }
        try? FileManager.default.removeItem(at: Paths.stateDir)
        if !statusLineInstalled() { try? FileManager.default.removeItem(at: Paths.hooksDir) }
    }

    // MARK: Cost in Claude's status line

    static var wrapperPath: URL { Paths.claudeDir.appendingPathComponent("rune-statusline.sh") }
    static var sidecarPath: URL { Paths.claudeDir.appendingPathComponent("rune-statusline-original.json") }

    static func statusLineIsRune(_ root: JSONValue) -> Bool {
        root["statusLine"]?["command"]?.stringValue?.contains(wrapperPath.path) ?? false
    }

    static func statusLineInstalled() -> Bool {
        guard let (root, _) = try? loadSettings() else { return false }
        return statusLineIsRune(root)
    }

    static func wrapperScript(original: String?, helper: String) -> String {
        var s = """
        #!/bin/bash
        # Generated by rune (statusLine cost-HUD). The Settings toggle removes
        # this and restores the previous statusLine exactly.
        json=$(cat)

        """
        let rune = shellQuote(helper)
        if let cmd = original {
            s += """
            base=$(printf '%s' "$json" | \(cmd))
            extra=$(printf '%s' "$json" | \(rune) statusline)
            if [ -n "$base" ] && [ -n "$extra" ]; then
              printf '%s %s' "$base" "$extra"
            else
              printf '%s%s' "$base" "$extra"
            fi

            """
        } else {
            s += "printf '%s' \"$(printf '%s' \"$json\" | \(rune) statusline)\"\n"
        }
        return s
    }

    static func installStatusLine() throws {
        var (root, existing) = try loadSettings()
        if statusLineIsRune(root) { return }
        try installHelper()
        try backup(existing)
        let original = root["statusLine"] ?? .null
        try writePrivateAtomically(Data(original.pretty().utf8), to: sidecarPath)
        var originalCmd: String?
        if original["type"]?.stringValue == "command" { originalCmd = original["command"]?.stringValue }
        try writePrivateAtomically(Data(wrapperScript(original: originalCmd, helper: Paths.installedHelper.path).utf8), to: wrapperPath)
        chmod(wrapperPath.path, 0o700)
        root["statusLine"] = .object([("type", .string("command")), ("command", .string(shellQuote(wrapperPath.path)))])
        try writeSettings(root)
    }

    static func uninstallStatusLine() throws {
        let existing = (try? String(contentsOf: settingsPath, encoding: .utf8)) ?? ""
        if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var (root, _) = try loadSettings()
            if statusLineIsRune(root) {
                let original = (try? String(contentsOf: sidecarPath, encoding: .utf8)).flatMap { try? JSONValue.parse($0) } ?? .null
                root["statusLine"] = original == .null ? nil : original
                try writeSettings(root)
            }
        }
        try? FileManager.default.removeItem(at: wrapperPath)
        try? FileManager.default.removeItem(at: sidecarPath)
        if !hooksInstalled() { try? FileManager.default.removeItem(at: Paths.hooksDir) }
    }
}
