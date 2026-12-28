// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Lean angle from cornering physics: tan(a) = v * w / g. The speed v comes from GPS, the rotation rate w about
/// the vertical from the iPhone's gyroscope, however it lies in the pocket. Without a sensor the GPS course is used.
/// This is the lean that bike and rider need together. The bike itself leans a few degrees
/// further because of its tyre width.
struct LeanMeter {
    private(set) var value = 0.0
    private var speed = 0.0, gps = 0.0, reach = 0.0, lastMotion = -Double.infinity
    private var left = 0.0, right = 0.0

    static func lean(speed: Double, rate: Double) -> Double { atan(speed * rate * .pi / 180 / 9.81) * 180 / .pi }

    /// Once per second, `turnRate` in degrees per second, positive to the right.
    mutating func gps(speed v: Double, turnRate: Double, dt: Double, at t: Double) {
        speed = v
        guard dt > 0, dt < 10 else { gps = 0; reach = 0; if t - lastMotion > 1 { value = 0 }; return }
        // Below 25 km/h and on course jumps the GPS course is too inaccurate.
        let raw = v > 7 && abs(turnRate) < 60 ? min(55, max(-55, Self.lean(speed: v, rate: turnRate))) : 0
        reach = max(abs(raw), reach * 0.5)
        gps += (raw - gps) * min(1, dt / 0.8)
        if t - lastMotion > 1 { value = gps; peak() }
    }

    /// Ten times per second, `rate` is the rotation about the vertical in degrees per second, positive to the right.
    mutating func motion(rate: Double, dt: Double, at t: Double) {
        lastMotion = t
        let raw = speed > 5 ? min(60, max(-60, Self.lean(speed: speed, rate: rate))) : 0
        value += (raw - value) * min(1, max(0, dt) / 0.35)
        // Peaks only count if the GPS course shows a bend too. Otherwise handling the iPhone would count.
        if abs(value) < reach + 12 { peak() }
    }

    private mutating func peak() { right = max(right, value); left = max(left, -value) }

    /// Largest lean to the left and right since the last call.
    mutating func takePeaks() -> (left: Double, right: Double) {
        defer { left = 0; right = 0 }
        return (left, right)
    }
}
