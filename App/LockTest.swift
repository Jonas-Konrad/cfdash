// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Measures whether frames keep arriving at the display while the iPhone is locked.
/// Repeated still frames do not count as new frames.
final class LockTest: @unchecked Sendable {
    struct Result: Equatable {
        var seconds = 0.0
        var fresh = 0
        var repeated = 0
        var longestGap = 0.0
        var fps: Double { seconds > 0 ? Double(fresh) / seconds : 0 }
        var passed: Bool { seconds >= 900 && longestGap <= 5 && fps >= 5 }
    }

    private let lock = NSLock()
    private var begin: TimeInterval?
    private var lastFresh: TimeInterval = 0
    private var current = Result()
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func enterBackground() {
        lock.lock(); defer { lock.unlock() }
        begin = now
        lastFresh = now
        current = Result()
    }

    func frame(repeated: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard begin != nil else { return }
        if repeated { current.repeated += 1; return }
        current.fresh += 1
        current.longestGap = max(current.longestGap, now - lastFresh)
        lastFresh = now
    }

    func leaveBackground() -> Result? {
        lock.lock(); defer { lock.unlock() }
        guard let start = begin else { return nil }
        begin = nil
        current.seconds = now - start
        current.longestGap = max(current.longestGap, now - lastFresh)
        return current
    }
}
