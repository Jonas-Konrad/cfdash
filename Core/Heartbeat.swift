// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Question and answer with another app. If the answer fails to come, the app counts as ended.
struct Heartbeat {
    enum Status { case unknown, alive, lost }

    static let every = 180.0, retry = 60.0, patience = 45.0, valid = 420.0

    private(set) var asked: Date?
    private(set) var seen: Date?
    /// Oldest question without an answer, and the number asked since then.
    private(set) var open: Date?
    private(set) var tries = 0

    mutating func ask(_ now: Date) {
        asked = now
        if open == nil { open = now }
        tries += 1
    }

    /// Returns how long the answer to the last question took.
    @discardableResult mutating func answer(_ now: Date) -> Double? {
        let took = open == nil ? nil : asked.map { now.timeIntervalSince($0) }
        seen = now
        open = nil
        tries = 0
        return took
    }

    /// After a pause an old, unanswered question no longer counts.
    mutating func pause() { asked = nil; open = nil; tries = 0 }

    func due(_ now: Date) -> Bool {
        guard let asked else { return true }
        // Follow up quickly at first, less often after four questions without an answer.
        return now.timeIntervalSince(asked) >= ((1...3).contains(tries) ? Self.retry : Self.every)
    }

    func status(_ now: Date) -> Status {
        if let open, now.timeIntervalSince(open) > Self.patience { return .lost }
        if let seen, now.timeIntervalSince(seen) < Self.valid { return .alive }
        return .unknown
    }
}
