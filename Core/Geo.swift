// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct Coord: Codable, Hashable {
    var lat: Double
    var lon: Double
    var valid: Bool { abs(lat) <= 85 && abs(lon) <= 180 && !(lat == 0 && lon == 0) }
}

/// World coordinate of the Web Mercator map, x and y from 0 to 1 (y to the south).
struct World: Equatable {
    var x: Double
    var y: Double
}

enum Geo {
    static let earth = 40_075_016.686

    static func world(_ c: Coord) -> World {
        let s = sin(c.lat * .pi / 180)
        return World(x: (c.lon + 180) / 360, y: 0.5 - log((1 + s) / (1 - s)) / (4 * .pi))
    }

    static func coord(_ w: World) -> Coord {
        Coord(lat: atan(sinh(.pi * (1 - 2 * w.y))) * 180 / .pi, lon: w.x * 360 - 180)
    }

    /// Metres per world unit at this latitude.
    static func metersPerWorld(_ lat: Double) -> Double { earth * cos(lat * .pi / 180) }

    static func distance(_ a: Coord, _ b: Coord) -> Double {
        let r = Double.pi / 180
        let dLat = (b.lat - a.lat) * r, dLon = (b.lon - a.lon) * r
        let h = pow(sin(dLat / 2), 2) + cos(a.lat * r) * cos(b.lat * r) * pow(sin(dLon / 2), 2)
        return 2 * 6_371_000 * asin(min(1, sqrt(h)))
    }

    /// Bearing in degrees, 0 = north, clockwise.
    static func bearing(_ a: Coord, _ b: Coord) -> Double {
        let r = Double.pi / 180
        let y = sin((b.lon - a.lon) * r) * cos(b.lat * r)
        let x = cos(a.lat * r) * sin(b.lat * r) - sin(a.lat * r) * cos(b.lat * r) * cos((b.lon - a.lon) * r)
        return normalize(atan2(y, x) / r)
    }

    static func move(_ c: Coord, meters: Double, bearing: Double) -> Coord {
        let b = bearing * .pi / 180
        return Coord(lat: c.lat + meters * cos(b) / 111_195,
                     lon: c.lon + meters * sin(b) / (111_195 * max(0.01, cos(c.lat * .pi / 180))))
    }

    /// Lines without the surroundings of every start and end, for pictures with a map. The hidden circles are
    /// centred on a coarse grid instead of the place itself, so their middle does not give it away.
    static func discreet(_ lines: [[Coord]], radius: Double = 2000) -> [[Coord]] {
        func snap(_ v: Double, _ step: Double) -> Double { ((v / step).rounded(.down) + 0.5) * step }
        let zones = Set(lines.flatMap { [$0.first, $0.last].compactMap { $0 } }.map { Coord(lat: snap($0.lat, 0.012), lon: snap($0.lon, 0.016)) })
        return lines.flatMap { line -> [[Coord]] in
            var parts: [[Coord]] = [[]]
            for c in line {
                if zones.contains(where: { distance($0, c) < radius }) { if parts[parts.count - 1].count > 0 { parts.append([]) } } else { parts[parts.count - 1].append(c) }
            }
            return parts.filter { $0.count > 1 }
        }
    }

    static func normalize(_ deg: Double) -> Double {
        let d = deg.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }

    /// Shortest rotation from a to b, from -180 to 180.
    static func turn(_ a: Double, _ b: Double) -> Double {
        let d = normalize(b - a)
        return d > 180 ? d - 360 : d
    }

    /// Google polyline, Valhalla uses six decimals.
    static func decodePolyline(_ text: String, precision: Double = 1e6) -> [Coord] {
        var out: [Coord] = []
        var lat = 0, lon = 0, value = 0, shift = 0, isLat = true
        for b in text.utf8 {
            let v = Int(b) - 63
            guard v >= 0, shift < 60 else { return out }
            value |= (v & 0x1f) << shift
            shift += 5
            if v >= 0x20 { continue }
            let delta = value & 1 == 1 ? ~(value >> 1) : value >> 1
            value = 0; shift = 0
            if isLat { lat += delta } else {
                lon += delta
                out.append(Coord(lat: Double(lat) / precision, lon: Double(lon) / precision))
            }
            isLat.toggle()
        }
        return out
    }

    static func encodePolyline(_ points: [Coord], precision: Double = 1e6) -> String {
        var out: [UInt8] = []
        var last = (0, 0)
        func put(_ d: Int) {
            var v = d < 0 ? ~(d << 1) : d << 1
            while v >= 0x20 { out.append(UInt8((v & 0x1f) | 0x20) + 63); v >>= 5 }
            out.append(UInt8(v) + 63)
        }
        for p in points {
            let q = (Int((p.lat * precision).rounded()), Int((p.lon * precision).rounded()))
            put(q.0 - last.0); put(q.1 - last.1)
            last = q
        }
        return String(decoding: out, as: UTF8.self)
    }
}

struct TileID: Hashable {
    var z: Int, x: Int, y: Int

    static func at(_ w: World, z: Int) -> TileID {
        let n = Double(1 << z)
        return TileID(z: z, x: min((1 << z) - 1, max(0, Int(w.x * n))), y: min((1 << z) - 1, max(0, Int(w.y * n))))
    }

    /// All tiles touched by a square around the centre.
    static func around(_ w: World, half: Double, z: Int) -> [TileID] {
        let a = at(World(x: w.x - half, y: w.y - half), z: z), b = at(World(x: w.x + half, y: w.y + half), z: z)
        return (a.y...b.y).flatMap { y in (a.x...b.x).map { TileID(z: z, x: $0, y: y) } }
    }
}
