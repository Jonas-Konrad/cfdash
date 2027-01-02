// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Turns the straight pieces of map lines into flowing curves. Every curve runs exactly through the
/// points of the map data, so junctions stay together and a route stays on its road. Real corners stay corners.
enum Smooth {
    /// Control points of a cubic curve between two points of the line.
    struct Bend: Equatable { var a: CGPoint, b: CGPoint }

    /// Up to this change of direction (radians) a point belongs to a curve, from `corner` on it is a corner.
    private static let full = 55 * Double.pi / 180, hairpin = 76 * Double.pi / 180, corner = 88 * Double.pi / 180
    /// Less than this is drawn straight, nobody can see it.
    private static let flat = 1.5 * Double.pi / 180

    /// One entry per piece between two points, nil = straight. `closed`: the last point equals the first.
    /// `tile`: size of the map tile the line was cut for. Pieces across its edge stay straight, because the
    /// neighbouring tile sees only a part of them and would bend them differently, which leaves a step.
    static func bends(_ p: [CGPoint], closed: Bool = false, tile: Double? = nil) -> [Bend?] {
        let n = p.count - 1
        guard n > 1 else { return Array(repeating: nil, count: max(0, n)) }
        var length = [Double](repeating: 0, count: n), angle = length
        for i in 0..<n {
            let dx = Double(p[i + 1].x - p[i].x), dy = Double(p[i + 1].y - p[i].y)
            length[i] = (dx * dx + dy * dy).squareRoot()
            angle[i] = atan2(dy, dx)
        }
        let stiff: [Bool]? = tile.map { size in
            let within = p.map { $0.x > 0 && $0.y > 0 && Double($0.x) < size && Double($0.y) < size }
            return (0..<n).map { !within[$0] || !within[$0 + 1] }
        }
        func fixed(_ i: Int) -> Bool { stiff?[i] ?? false }
        // Change of direction at every point, 0 at open ends and corners.
        var turn = [Double](repeating: 0, count: n + 1), any = false
        for i in 0...n {
            if i == 0 || i == n, !closed { continue }
            let before = i == 0 ? n - 1 : i - 1, after = i == n ? 0 : i
            guard length[before] > 0, length[after] > 0 else { continue }
            var d = angle[after] - angle[before]
            if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
            if abs(d) < flat || abs(d) >= corner || fixed(before) && fixed(after) { continue }
            turn[i] = d
            any = true
        }
        guard any else { return Array(repeating: nil, count: n) }
        /// 1 = the piece bends evenly in one direction, 0 = it leads from a straight or the other direction into a bend.
        func arc(_ i: Int) -> Double {
            let a = turn[i], b = turn[i + 1]
            return a * b > 0 ? min(abs(a), abs(b)) / max(abs(a), abs(b)) : 0
        }
        /// Angle between the curve and the pieces before and after a point.
        func share(_ i: Int) -> (before: Double, after: Double) {
            let d = turn[i]
            if d == 0 { return (0, 0) }
            let j = i == 0 ? n - 1 : i - 1, k = i == n ? 0 : i
            // As on a circle the longer piece bends more, but a straight next to a bend stays straight.
            let u = min(length[j], 2 * length[k]) * (fixed(j) ? 0 : 0.15 + arc(j)), v = min(length[k], 2 * length[j]) * (fixed(k) ? 0 : 0.15 + arc(k))
            // Two or more strong turns in the same direction are a hairpin, a single one is rather a corner.
            let most = max(arc(j), arc(k)) > 0.5 ? hairpin : full
            let w = d * min(1, (corner - abs(d)) / (corner - most))
            return (w * u / (u + v), w * v / (u + v))
        }
        /// Length of the handle at one end of piece `i`. Short where the bend belongs to one point only.
        func reach(_ i: Int, next: Int?, other: Int?, _ a: Double) -> Double {
            let l = min(length[i], next.map { 2 * length[$0] } ?? length[i]), c = cos(a / 2)
            return l / (3 * c * c) * max(0.4, arc(i), other.map(arc) ?? 0)
        }
        return (0..<n).map { i in
            if fixed(i) { return nil }
            let from = share(i).after, to = share(i + 1).before
            if abs(from) < flat / 2, abs(to) < flat / 2 { return nil }
            let before = i > 0 ? i - 1 : closed ? n - 1 : nil, after = i < n - 1 ? i + 1 : closed ? 0 : nil
            let h = reach(i, next: before, other: before, from), g = reach(i, next: after, other: after, to)
            let s = angle[i] - from, e = angle[i] + to
            return Bend(a: CGPoint(x: Double(p[i].x) + h * cos(s), y: Double(p[i].y) + h * sin(s)),
                        b: CGPoint(x: Double(p[i + 1].x) - g * cos(e), y: Double(p[i + 1].y) - g * sin(e)))
        }
    }

    /// Point and direction of a curve, `t` from 0 to 1.
    static func at(_ t: Double, _ p: CGPoint, _ c: Bend, _ q: CGPoint) -> (point: CGPoint, dx: Double, dy: Double) {
        let u = 1 - t
        func value(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> (Double, Double) {
            let a = Double(a), b = Double(b), c = Double(c), d = Double(d)
            return (u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d, 3 * (u * u * (b - a) + 2 * u * t * (c - b) + t * t * (d - c)))
        }
        let x = value(p.x, c.a.x, c.b.x, q.x), y = value(p.y, c.a.y, c.b.y, q.y)
        return (CGPoint(x: x.0, y: y.0), x.1, y.1)
    }

    /// How far a point has come along the straight from `p` to `q`, from 0 to 1.
    static func progress(_ x: CGPoint, _ p: CGPoint, _ q: CGPoint) -> Double {
        let dx = Double(q.x - p.x), dy = Double(q.y - p.y), l = dx * dx + dy * dy
        return l > 0 ? (Double(x.x - p.x) * dx + Double(x.y - p.y) * dy) / l : 0
    }
}
