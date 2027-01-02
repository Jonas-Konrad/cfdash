// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Detects the double and triple press of a handlebar button. The display reports ▲ and ▼ only as volume changes.
/// Exactly two or three steps in the same direction in quick succession count, a single press
/// or holding the button stays normal volume.
struct Presses {
    static let window = 0.6
    private var list: [(up: Bool, at: Double)] = []
    private var before: Float = 0

    mutating func change(from old: Float, to new: Float, at t: Double) {
        if let l = list.last, t - l.at > Self.window { list = [] }
        if list.isEmpty { before = old }
        list.append((new > old, t))
    }

    /// Call after a short pause. Returns the direction, the number of presses and the previous volume.
    mutating func settle(at t: Double) -> (up: Bool, count: Int, volume: Float)? {
        guard let l = list.last, t - l.at >= Self.window * 0.75 else { return nil }
        defer { list = [] }
        return (2...3).contains(list.count) && list.allSatisfy { $0.up == l.up } ? (l.up, list.count, before) : nil
    }
}
