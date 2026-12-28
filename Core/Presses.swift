// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Detects the double press of a handlebar button. The display reports ▲ and ▼ only as volume changes.
/// Exactly two steps in the same direction in quick succession count as a double press, a single press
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

    /// Call after a short pause. Returns the direction and the previous volume.
    mutating func settle(at t: Double) -> (up: Bool, volume: Float)? {
        guard let l = list.last, t - l.at >= Self.window * 0.75 else { return nil }
        defer { list = [] }
        return list.count == 2 && list[0].up == list[1].up ? (l.up, before) : nil
    }
}
