import Foundation

/// How much a live session needs you, most urgent first.
enum Need: Int, Comparable {
    case blocked = 0, justFinished, yourTurn, working

    static func < (a: Need, b: Need) -> Bool { a.rawValue < b.rawValue }
    var isWaiting: Bool { self != .working }

    var title: String {
        switch self {
        case .blocked: return "Needs permission"
        case .justFinished: return "Just finished"
        case .yourTurn: return "Your turn"
        case .working: return "Working"
        }
    }
    var pill: String {
        switch self {
        case .blocked: return "Permission"
        case .justFinished: return "Finished"
        case .yourTurn: return "Your turn"
        case .working: return "Working"
        }
    }
    var symbol: String {
        switch self {
        case .blocked: return "hand.raised.fill"
        case .justFinished: return "checkmark.circle.fill"
        case .yourTurn: return "bubble.left.fill"
        case .working: return "circle.dotted"
        }
    }
}

struct QueueEntry: Identifiable, Equatable {
    var id: String { sessionID }
    var sessionID: String
    var projectPath: String
    var title: String
    var need: Need
    var updatedAt: Int64
    /// What the UI shows as "5m ago": when it started waiting, or, for a working
    /// session, its latest output (the heartbeat only moves on status changes).
    var activeAt: Int64
    var costUSD: Double
    var hint: String?
    var model: String
    var entrypoint: String?
}

enum Classifier {
    static let justFinishedWindowMs: Int64 = 90_000

    /// The busy/idle heartbeat is the baseline; a hook state at least as fresh as
    /// the heartbeat overrides it with the exact phase.
    static func classify(status: RunStatus, updatedAt: Int64, now: Int64, hook: HookState?) -> (Need, String?) {
        let heuristic: Need
        switch status {
        case .busy: heuristic = .working
        case .idle: heuristic = (updatedAt > 0 && now - updatedAt <= justFinishedWindowMs) ? .justFinished : .yourTurn
        }
        guard let h = hook, h.updatedAtMs >= updatedAt else { return (heuristic, hook?.hint) }
        switch h.phase {
        case .awaitingPermission: return (.blocked, h.hint)
        case .working: return (.working, h.hint)
        case .awaitingInput: return (.yourTurn, h.hint)
        case .finished: return (now - h.updatedAtMs <= justFinishedWindowMs ? .justFinished : .yourTurn, h.hint)
        }
    }
}
