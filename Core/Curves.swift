// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Rates how much fun a road is on a motorcycle. Every bend gets the lean angle it needs at the legal speed:
/// a tight corner at 30 km/h counts little, a flowing bend on a country road a lot.
enum Curves {
    static let step = 15.0
    /// Value in a list of speeds for a point within a town. Nothing counts there.
    static let town: UInt8 = 1

    /// Share of the way in bends, from 0 to 1. `pace` is the legal speed per shape point in km/h, 0 = unknown.
    static func share(_ shape: [Coord], pace: [UInt8] = []) -> Double {
        let p = samples(shape, step)
        guard p.count > 6 else { return 0 }
        let dirs = zip(p, p.dropFirst()).map { Geo.bearing($0.c, $1.c) }
        // Lean angle per sample in degrees, positive to the right.
        var lean = [Double](repeating: 0, count: p.count)
        for i in 2..<(dirs.count - 2) {
            let t = Geo.turn(dirs[i - 2], dirs[i + 2])
            // Turning back on the spot is not a bend.
            guard abs(t) > 1, abs(t) < 150 else { continue }
            let v = pace.count == shape.count ? pace[p[i].index] : 0
            if v == town { continue }
            let radius = 4 * step / (abs(t) * .pi / 180)
            // Nobody has to lean more than 30 degrees, and 100 km/h is enough everywhere.
            let speed = min(100 / 3.6, (tan(30 * .pi / 180) * 9.81 * radius).squareRoot(), v == 0 ? .infinity : Double(v) / 3.6)
            lean[i] = atan(speed * speed / (9.81 * radius)) * 180 / .pi * (t > 0 ? 1 : -1)
        }
        var sum = 0.0, i = 0
        while i < lean.count {
            guard abs(lean[i]) >= 12 else { i += 1; continue }
            var j = i
            while j < lean.count, abs(lean[j]) >= 12, (lean[j] > 0) == (lean[i] > 0) { j += 1 }
            // A single sample is a kink in the drawing or a junction.
            if j - i >= 2 { sum += lean[i..<j].reduce(0) { $0 + min(1, abs($1) / 30) } }
            i = j
        }
        return sum / Double(p.count)
    }

    /// Share of the way that leads over a road already used before, from 0 to 1.
    static func overlap(_ shape: [Coord]) -> Double {
        let p = samples(shape, 40)
        guard let first = p.first else { return 0 }
        struct Cell: Hashable { var x: Int, y: Int }
        let wide = max(0.05, cos(first.c.lat * .pi / 180))
        var seen: [Cell: Int] = [:], hits = 0
        for (i, s) in p.enumerated() {
            let c = Cell(x: Int((s.c.lon * 2000 * wide).rounded(.down)), y: Int((s.c.lat * 2000).rounded(.down)))
            // The earliest visit decides; a bend alone does not last that long.
            if (-1...1).contains(where: { x in (-1...1).contains { y in seen[Cell(x: c.x + x, y: c.y + y)].map { i - $0 > 12 } ?? false } }) { hits += 1 }
            if seen[c] == nil { seen[c] = i }
        }
        return Double(hits) / Double(p.count)
    }

    /// Value for comparing routes: bends count, roads ridden twice and a missed length of a round trip do not.
    static func rank(_ shape: [Coord], pace: [UInt8] = [], length: Double = 0, wanted: Double? = nil) -> Double {
        let miss = wanted.map { max(0, abs(length / max(1, $0) - 1) - 0.15) * 2 } ?? 0
        return share(shape, pace: pace) * max(0, 1 - 1.5 * overlap(shape)) * max(0, 1 - miss)
    }

    /// Points at equal distances with the index of the shape point before them.
    private static func samples(_ line: [Coord], _ step: Double) -> [(c: Coord, index: Int)] {
        guard let first = line.first else { return [] }
        var out = [(c: first, index: 0)], rest = step
        for i in 1..<max(1, line.count) {
            let a = line[i - 1], b = line[i], d = Geo.distance(a, b)
            guard d > 0 else { continue }
            var at = rest
            while at <= d {
                let f = at / d
                out.append((Coord(lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f), i - 1))
                at += step
            }
            rest = at - d
        }
        return out
    }

    // MARK: Places that lead a route elsewhere

    /// Places beside the direct line. A route through each of them is a candidate for the most twisty way.
    static func detours(from a: Coord, to b: Coord) -> [Coord] {
        let d = Geo.distance(a, b), dir = Geo.bearing(a, b)
        return [(0.5, 0.25), (0.5, -0.25), (0.5, 0.45), (0.5, -0.45), (0.3, 0.3), (0.3, -0.3), (0.7, 0.3), (0.7, -0.3)].map { along, side in
            let off = min(40_000, max(3000, abs(side) * d))
            return Geo.move(Geo.move(a, meters: d * along, bearing: dir), meters: off, bearing: dir + (side > 0 ? 90 : -90))
        }
    }

    /// Parts ridden to a turning point and back on the same road. `p` has a point every 20 m, the indices refer to it.
    /// Turning can be a loop of up to 2 km through a village; the longer it is, the more of the road has to be the same.
    private static func spurs(_ p: [Coord]) -> [ClosedRange<Int>] {
        /// Follows both directions of the road from a pair of points, away from the turning point or towards it.
        func walk(_ from: Int, _ to: Int, away: Bool) -> (i: Int, j: Int, steps: Int) {
            var i = from, j = to, steps = 0
            while true {
                let next = away ? i - 1 : i + 1
                guard p.indices.contains(next) else { break }
                let low = away ? j : max(next + 2, j - 3), high = away ? min(p.count - 1, j + 3) : j
                guard low <= high, let best = (low...high).map({ (Geo.distance(p[next], p[$0]), $0) }).min(by: { $0.0 < $1.0 }), best.0 < 35 else { break }
                i = next; j = best.1; steps += 1
            }
            return (i, j, steps)
        }
        var out: [ClosedRange<Int>] = [], i = 0
        while i + 20 < p.count {
            guard let back = ((i + 20)...min(p.count - 1, i + 100)).first(where: { abs(p[$0].lat - p[i].lat) < 0.0004 && Geo.distance(p[i], p[$0]) < 35 }) else { i += 1; continue }
            let outer = walk(i, back, away: true), inner = walk(i, back, away: false)
            if outer.steps + inner.steps + 1 >= (inner.j - inner.i <= 16 ? 10 : 25) { out.append(outer.i...outer.j); i = outer.j } else { i += 1 }
        }
        return out
    }

    /// A place to pass can lie at the end of a side road. Then it moves to the junction, and the next calculation
    /// stays on the way. nil if nothing has to change. The first and last 500 m are free, there may be only one road.
    static func straightened(_ way: [Stop], on shape: [Coord]) -> [Stop]? {
        let p = samples(shape, 20).map(\.c), found = spurs(p).filter { $0.lowerBound > 25 && $0.upperBound < p.count - 25 }
        guard !found.isEmpty else { return nil }
        var out = way, changed = false
        for (i, s) in way.enumerated() where s.radius != nil {
            guard let c = s.coord, let at = p.indices.min(by: { Geo.distance(p[$0], c) < Geo.distance(p[$1], c) }),
                  let hit = found.first(where: { at >= $0.lowerBound - 5 && at <= $0.upperBound + 5 }) else { continue }
            out[i].coord = p[hit.lowerBound]
            out[i].radius = 100
            changed = true
        }
        return changed ? out : nil
    }

    /// Next size of a round trip after trying `tries`. Between a too short and a too long one lies the middle,
    /// because the length on real roads jumps from one valley to the next.
    static func scale(_ tries: [(scale: Double, length: Double)], wanted: Double) -> Double {
        guard let last = tries.last else { return 1 }
        if let low = tries.filter({ $0.length < wanted }).map(\.scale).max(), let high = tries.filter({ $0.length >= wanted }).map(\.scale).min(), low < high { return (low + high) / 2 }
        return last.scale * min(2, max(0.5, wanted / max(1, last.length)))
    }

    /// Three places on a circle that begins and ends at the start and lies in the wanted direction.
    /// `scale` corrects the size once the length on real roads is known.
    static func circle(_ start: Coord, length: Double, heading: Double, scale: Double = 1, reversed: Bool = false) -> [Coord] {
        // Roads are about a quarter longer than the circle.
        let radius = length / (2 * .pi) / 1.25 * scale, middle = Geo.move(start, meters: radius, bearing: heading)
        let p = [90.0, 180, 270].map { Geo.move(middle, meters: radius, bearing: heading + 180 + $0) }
        return reversed ? p.reversed() : p
    }
}
