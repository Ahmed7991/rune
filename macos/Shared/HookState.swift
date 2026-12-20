import Foundation

/// The exact phase a session is in, as reported by rune's opt-in hooks.
enum HookPhase: String {
    case working
    case awaitingPermission = "awaiting_permission"
    case awaitingInput = "awaiting_input"
    case finished
}

struct HookState: Equatable {
    var phase: HookPhase
    var hint: String?
    var updatedAtMs: Int64

    static func read(sessionID: String) -> HookState? {
        guard isValidSessionID(sessionID) else { return nil }
        let url = Paths.stateDir.appendingPathComponent("\(sessionID).json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["phase"] as? String, let phase = HookPhase(rawValue: raw) else { return nil }
        let hint = (obj["hint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let at = (obj["updated_at_ms"] as? NSNumber)?.int64Value ?? 0
        return HookState(phase: phase, hint: (hint?.isEmpty ?? true) ? nil : hint, updatedAtMs: at)
    }

    func write(sessionID: String) {
        let dir = Paths.stateDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let obj: [String: Any] = [
            "session_id": sessionID,
            "phase": phase.rawValue,
            "hint": hint ?? "",
            "updated_at_ms": updatedAtMs,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        try? writePrivateAtomically(data, to: dir.appendingPathComponent("\(sessionID).json"))
    }
}
