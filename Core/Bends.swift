// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// One bend of a road or a ridden track.
struct Bend: Equatable {
    /// Metres from the start of the line.
    var start: Double, end: Double
    /// Change of direction in degrees, positive to the right.
    var angle: Double
    /// Smallest radius in metres.
    var radius: Double
    var right: Bool { angle > 0 }

    enum Grade: Int { case medium, sharp, hairpin }
    var grade: Grade { abs(angle) > 120 && radius < 45 ? .hairpin : radius < 60 ? .sharp : .medium }

    /// Speed in m/s at which the bend needs this lean angle.
    func speed(lean: Double) -> Double { (tan(lean * .pi / 180) * 9.81 * radius).squareRoot() }
}

/// Finds bends in the shape of a line. Map data is a rough drawing of the road, so everything here is an estimate.
enum Bends {
    static let step = 10.0

    /// Points every 10 m.
    static func even(_ line: [Coord]) -> [Coord] {
        guard var at = line.first else { return [] }
        var out = [at], rest = step
        for b in line.dropFirst() {
            var d = Geo.distance(at, b)
            guard d > 0 else { continue }
            let dir = Geo.bearing(at, b)
            while d >= rest {
                at = Geo.move(at, meters: rest, bearing: dir)
                out.append(at)
                d -= rest
                rest = step
            }
            rest -= d
            at = b
        }
        return out
    }

    /// `reach`: the direction is compared this many metres before and after each point. Use more for noisy GPS tracks.
    static func find(_ line: [Coord], reach: Double = 20, widest: Double = 200, least: Double = 25) -> [Bend] {
        let p = even(line), n = max(1, Int(reach / step))
        guard p.count > 2 * n + 1 else { return [] }
        // Change of direction per metre, smoothed over the reach.
        var bend = [Double](repeating: 0, count: p.count)
        for i in n..<(p.count - n) {
            let t = Geo.turn(Geo.bearing(p[i - n], p[i]), Geo.bearing(p[i], p[i + n]))
            // Turning back on the spot is not a bend.
            bend[i] = abs(t) > 160 ? 0 : t / (Double(n) * step)
        }
        let limit = 180 / (.pi * widest)
        var out: [Bend] = [], i = n
        while i < p.count - n {
            guard abs(bend[i]) >= limit else { i += 1; continue }
            let sign = bend[i] > 0
            var j = i, gap = 0, k = i
            // Short straight pieces inside a bend come from the drawing, not from the road.
            while k < p.count - n, gap <= 2 {
                if abs(bend[k]) >= limit, (bend[k] > 0) == sign { j = k; gap = 0 } else if abs(bend[k]) >= limit { break } else { gap += 1 }
                k += 1
            }
            let sum = bend[i...j].reduce(0) { $0 + $1 * step }, top = bend[i...j].map { abs($0) }.max() ?? limit
            if abs(sum) >= least { out.append(Bend(start: Double(i) * step, end: Double(j) * step, angle: sum, radius: 180 / (.pi * top))) }
            i = j + 1
        }
        return out
    }

    /// The next bend worth a warning: it is close and needs clearly less than the current speed.
    static func ahead(_ bends: [Bend], done: Double, speed: Double, turns: [Double]) -> (bend: Bend, distance: Double)? {
        guard speed > 8 else { return nil }
        for b in bends where b.start > done {
            let d = b.start - done
            // About seven seconds ahead, but never so far that several bends could be meant.
            guard d < min(260, max(60, speed * 7)) else { return nil }
            // At a turn of the route the instruction already says everything.
            if turns.contains(where: { $0 > b.start - 40 && $0 < b.end + 40 }) { continue }
            if b.radius < 130, b.speed(lean: 22) < speed { return (b, d) }
        }
        return nil
    }
}

/// Bends of a stored ride with the lean angle in each.
struct BendReport: Equatable {
    struct Item: Equatable, Identifiable {
        var id: Int
        var bend: Bend
        /// Index of the recorded point in the middle of the bend.
        var point: Int
        var meters: Double
        var lean: Double?
        var speed: Double
    }
    var items: [Item] = []
    var left: [Item] { items.filter { !$0.bend.right } }
    var right: [Item] { items.filter { $0.bend.right } }

    static func lean(_ list: [Item]) -> Double? {
        let v = list.compactMap(\.lean)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    /// Bends with the most lean first.
    var best: [Item] { items.filter { $0.lean != nil }.sorted { ($0.lean ?? 0) > ($1.lean ?? 0) } }

    /// Number of bends in steps of 10 degrees of lean, the last one is open to the top.
    static func steps(_ list: [Item]) -> [Int] {
        var out = [0, 0, 0, 0]
        for l in list.compactMap(\.lean) { out[min(3, Int(l / 10))] += 1 }
        return out
    }

    init(_ p: [RidePoint]) {
        guard p.count > 3 else { return }
        // Gaps in the recording would look like bends, so every stretch is measured on its own.
        var parts: [[Int]] = [[0]], along = [0.0]
        for i in 1..<p.count {
            let d = Geo.distance(p[i - 1].c, p[i].c)
            along.append(along[i - 1] + d)
            if d > 120 || p[i].t.timeIntervalSince(p[i - 1].t) > 30 { parts.append([]) }
            parts[parts.count - 1].append(i)
        }
        for part in parts where part.count > 3 {
            let base = along[part[0]]
            for b in Bends.find(part.map { p[$0].c }, reach: 30, widest: 220, least: 30) {
                // The line is a little shorter than the sum of its points, the tolerance covers that.
                let inside = part.filter { along[$0] - base >= b.start - 15 && along[$0] - base <= b.end + 25 }
                guard !inside.isEmpty else { continue }
                let mid = base + (b.start + b.end) / 2
                let at = inside.min { abs(along[$0] - mid) < abs(along[$1] - mid) } ?? inside[0]
                // Walking pace and manoeuvring do not count.
                let v = inside.map { p[$0].v }.min() ?? 0
                guard v > 4 else { continue }
                let l = inside.compactMap { p[$0].l }.map { b.right ? $0 : -$0 }.max().map { max(0, $0) }
                items.append(Item(id: items.count, bend: b, point: at, meters: along[at], lean: l, speed: v))
            }
        }
    }
}
