import Foundation

enum Fuzzy {
    /// Subsequence match with bonuses for consecutive hits and word starts;
    /// nil when any query character is unmatched. Same scoring as the Linux build.
    static func score(_ query: String, _ haystack: String) -> Int? {
        let q = Array(query.lowercased())
        let h = Array(haystack.lowercased())
        if q.isEmpty { return 0 }
        var score = 0
        var qi = 0
        var last: Int? = nil
        for (i, c) in h.enumerated() where qi < q.count {
            guard c == q[qi] else { continue }
            score += (last.map { $0 + 1 == i } ?? false) ? 5 : 1
            if i == 0 || !(h[i - 1].isLetter || h[i - 1].isNumber) { score += 3 }
            last = i
            qi += 1
        }
        guard qi == q.count else { return nil }
        return score - h.count / 10
    }
}
