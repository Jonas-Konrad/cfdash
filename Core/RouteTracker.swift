// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Tracks the ride along the route: position, next instruction, remainder, deviation.
struct RouteTracker {
    private(set) var route: Route
    /// Distance from the start to each shape point in metres.
    let along: [Double]
    /// The route as it is drawn: map coordinates and the curve of every piece.
    private let line: [CGPoint]
    private let bends: [Smooth.Bend?]
    private(set) var segment = 0
    private(set) var done = 0.0
    private(set) var offRoute = false
    /// Closest point of the route while off it.
    private(set) var away: (coord: Coord, distance: Double)?
    private var misses = 0

    init(_ route: Route) {
        self.route = route
        var sum = 0.0, list = [0.0]
        for (a, b) in zip(route.shape, route.shape.dropFirst()) { sum += Geo.distance(a, b); list.append(sum) }
        along = list
        line = route.shape.map { let w = Geo.world($0); return CGPoint(x: w.x, y: w.y) }
        bends = Smooth.bends(line)
    }

    mutating func setLimits(_ l: [UInt8]) { route.limits = l }

    var remaining: Double { max(0, (along.last ?? 0) - done) }
    var secondsLeft: Double { route.length > 0 ? route.duration * remaining / route.length : 0 }
    var arrived: Bool { remaining < 25 }

    mutating func update(_ c: Coord, accuracy: Double, speed: Double, heading: Double?) {
        let back = max(0, segment - 3)
        var end = segment
        while end < route.shape.count - 2, along[end] - done < max(250, speed * 12) { end += 1 }
        var hit = nearest(c, back...max(back, end), heading)
        let limit = 30 + min(40, max(0, accuracy))
        if hit.distance > limit { hit = nearest(c, 0...(route.shape.count - 2), heading) }
        if hit.distance <= limit {
            misses = 0
            offRoute = false
            away = nil
            segment = hit.segment
            done = hit.along
        } else {
            misses += 1
            if misses >= 4, speed > 2 { offRoute = true }
            if offRoute {
                let a = route.shape[hit.segment], b = route.shape[hit.segment + 1], len = along[hit.segment + 1] - along[hit.segment]
                let t = len > 0 ? (hit.along - along[hit.segment]) / len : 0
                away = (Coord(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t), hit.distance)
            }
        }
    }

    private func nearest(_ c: Coord, _ range: ClosedRange<Int>, _ heading: Double?) -> (distance: Double, segment: Int, along: Double) {
        let kx = 111_195 * cos(c.lat * .pi / 180), ky = 111_195.0
        var best = (score: Double.infinity, distance: Double.infinity, segment: range.lowerBound, along: done)
        for i in range {
            let a = route.shape[i], b = route.shape[i + 1]
            let ax = (a.lon - c.lon) * kx, ay = (a.lat - c.lat) * ky
            let dx = (b.lon - a.lon) * kx, dy = (b.lat - a.lat) * ky
            let len = dx * dx + dy * dy
            let t = len > 0 ? min(1, max(0, -(ax * dx + ay * dy) / len)) : 0
            let d = hypot(ax + t * dx, ay + t * dy)
            // Oncoming lanes and hairpins: a segment in the direction of travel wins at a similar distance.
            let wrong = heading.map { len > 0 && abs(Geo.turn($0, Geo.normalize(atan2(dx, dy) * 180 / .pi))) > 100 } ?? false
            let score = d + (wrong ? 25 : 0)
            if score < best.score { best = (score, d, i, along[i] + t * (along[i + 1] - along[i])) }
        }
        return (best.distance, best.segment, best.along)
    }

    /// Point and bearing at a position on the route, for smooth movement between two GPS points.
    func point(at meters: Double) -> (coord: Coord, heading: Double) {
        let m = min(max(0, meters), along.last ?? 0)
        var i = segment
        while i > 0, along[i] > m { i -= 1 }
        while i < along.count - 2, along[i + 1] < m { i += 1 }
        let a = route.shape[i], b = route.shape[i + 1], len = along[i + 1] - along[i]
        let t = len > 0 ? (m - along[i]) / len : 0
        guard let bend = bends[i], len > 0 else {
            return (Coord(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t), Geo.bearing(a, b))
        }
        // The place on the curve beside the same place on the straight piece.
        var low = 0.0, high = 1.0
        for _ in 0..<14 {
            let mid = (low + high) / 2
            if Smooth.progress(Smooth.at(mid, line[i], bend, line[i + 1]).point, line[i], line[i + 1]) < t { low = mid } else { high = mid }
        }
        let c = Smooth.at((low + high) / 2, line[i], bend, line[i + 1])
        return (Geo.coord(World(x: c.point.x, y: c.point.y)), Geo.normalize(atan2(c.dx, -c.dy) * 180 / .pi))
    }

    /// Part of the route as a flowing line in map coordinates.
    func stretch(_ from: Double, _ to: Double) -> [World] {
        var i = segment
        while i > 0, along[i] > from { i -= 1 }
        var out = [Geo.world(point(at: from).coord)]
        while i < bends.count, along[i] < to {
            if along[i] > from { out.append(World(x: line[i].x, y: line[i].y)) }
            if let b = bends[i] {
                for k in 1..<8 {
                    let p = Smooth.at(Double(k) / 8, line[i], b, line[i + 1]).point
                    let m = along[i] + Smooth.progress(p, line[i], line[i + 1]) * (along[i + 1] - along[i])
                    if m > from, m < to { out.append(World(x: p.x, y: p.y)) }
                }
            }
            i += 1
        }
        out.append(Geo.world(point(at: to).coord))
        return out
    }

    /// Next instruction ahead of the rider with its distance, plus the one after it.
    var next: (maneuver: Maneuver, distance: Double, then: Maneuver?, thenDistance: Double)? {
        guard let i = route.maneuvers.firstIndex(where: { $0.turn != .start && along[$0.index] > done - 5 }) else { return nil }
        let m = route.maneuvers[i], then = i + 1 < route.maneuvers.count ? route.maneuvers[i + 1] : nil
        return (m, max(0, along[m.index] - done), then, then.map { along[$0.index] - along[m.index] } ?? 0)
    }

    var limit: UInt8 { segment < route.limits.count ? route.limits[segment] : 0 }
}
