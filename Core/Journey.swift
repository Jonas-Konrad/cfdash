// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The route as a journey: steps with times, elevation profile and weather on the way.
enum Journey {
    struct Step: Identifiable, Equatable {
        var id: Int
        var turn: Turn
        var title: String
        var meters: Double
        /// Seconds from the start of the route.
        var seconds: Double
    }

    struct Height: Equatable { var meters: Double; var height: Double }

    struct Sky: Equatable { var meters: Double; var time: Date; var temp: Double; var chance: Int; var code: Int }

    struct Spot { var coord: Coord; var meters: Double; var seconds: Double }

    /// Turns without the plain "continue straight" messages.
    static func steps(_ r: Route, along: [Double]) -> [Step] {
        let total = max(1, along.last ?? 1)
        return r.maneuvers.enumerated().compactMap { i, m in
            guard m.turn != .straight, along.indices.contains(m.index) else { return nil }
            let d = along[m.index]
            return Step(id: i, turn: m.turn, title: m.street.isEmpty ? m.text : m.street, meters: d, seconds: r.duration * d / total)
        }
    }

    /// Evenly spaced points on the route, including start and end.
    static func spots(_ r: Route, along: [Double], count: Int) -> [Spot] {
        guard r.shape.count > 1, along.count == r.shape.count, count > 1, let total = along.last, total > 0 else { return [] }
        var i = 0
        return (0..<count).map { n in
            let m = total * Double(n) / Double(count - 1)
            while i < along.count - 2, along[i + 1] < m { i += 1 }
            let len = along[i + 1] - along[i], t = len > 0 ? min(1, (m - along[i]) / len) : 0
            let a = r.shape[i], b = r.shape[i + 1]
            return Spot(coord: Coord(lat: a.lat + (b.lat - a.lat) * t, lon: a.lon + (b.lon - a.lon) * t), meters: m, seconds: r.duration * m / total)
        }
    }

    private static func list(_ s: [Spot], _ digits: Int, _ v: (Coord) -> Double) -> String {
        s.map { String(format: "%.\(digits)f", v($0.coord)) }.joined(separator: ",")
    }

    /// At most 100 points per request. Three decimals (about 100 m) match the resolution of the elevation model.
    static func heightURL(_ s: [Spot]) -> String {
        "https://api.open-meteo.com/v1/elevation?latitude=\(list(s, 3, \.lat))&longitude=\(list(s, 3, \.lon))"
    }

    static func heights(_ data: Data, _ s: [Spot]) -> [Height] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let h = o["elevation"] as? [Double], h.count == s.count else { return [] }
        return zip(s, h).map { Height(meters: $0.meters, height: $1) }
    }

    static func climb(_ h: [Height]) -> (up: Double, down: Double) {
        zip(h, h.dropFirst()).reduce((0, 0)) { s, p in
            let d = p.1.height - p.0.height
            return d > 0 ? (s.0 + d, s.1) : (s.0, s.1 - d)
        }
    }

    static func skyURL(_ s: [Spot]) -> String {
        "https://api.open-meteo.com/v1/forecast?latitude=\(list(s, 2, \.lat))&longitude=\(list(s, 2, \.lon))&hourly=temperature_2m,precipitation_probability,weather_code&forecast_days=3&timeformat=unixtime&timezone=GMT"
    }

    /// Forecast at each place for the hour you will be there.
    static func sky(_ data: Data, _ s: [Spot], start: Date) -> [Sky] {
        let o = try? JSONSerialization.jsonObject(with: data)
        let all = o as? [[String: Any]] ?? (o as? [String: Any]).map { [$0] } ?? []
        guard all.count == s.count else { return [] }
        return zip(s, all).compactMap { spot, p in
            let at = start.addingTimeInterval(spot.seconds), t = at.timeIntervalSince1970
            guard let h = p["hourly"] as? [String: Any], let time = h["time"] as? [Double],
                  let i = time.indices.min(by: { abs(time[$0] - t) < abs(time[$1] - t) }), abs(time[i] - t) < 3700,
                  let temp = (h["temperature_2m"] as? [Any])?[safe: i] as? Double else { return nil }
            return Sky(meters: spot.meters, time: at, temp: temp, chance: (h["precipitation_probability"] as? [Any])?[safe: i] as? Int ?? 0,
                       code: (h["weather_code"] as? [Any])?[safe: i] as? Int ?? 0)
        }
    }

    /// SF Symbol and word for the WMO weather code.
    static func look(_ code: Int, night: Bool) -> (icon: String, word: String) {
        switch code {
        case 0, 1: return (night ? "moon.stars.fill" : "sun.max.fill", tr("Clear"))
        case 2: return (night ? "cloud.moon.fill" : "cloud.sun.fill", tr("Cloudy"))
        case 45, 48: return ("cloud.fog.fill", tr("Fog"))
        case 51...57: return ("cloud.drizzle.fill", tr("Drizzle"))
        case 61...67, 80...82: return ("cloud.rain.fill", tr("Rain"))
        case 71...77, 85, 86: return ("cloud.snow.fill", tr("Snow"))
        case 95...99: return ("cloud.bolt.rain.fill", tr("Thunderstorm"))
        default: return ("cloud.fill", tr("Overcast"))
        }
    }

    /// Places at most `reach` metres from the route, in the direction of travel. Returns the position on the route.
    static func place(_ c: Coord, on shape: [Coord], along: [Double], from done: Double, reach: Double) -> Double? {
        var best = (reach, -1.0)
        for (i, p) in shape.enumerated() where along[i] >= done {
            let d = Geo.distance(p, c)
            if d < best.0 { best = (d, along[i]) }
        }
        return best.1 < 0 ? nil : best.1
    }
}

extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }

/// Numbers for the passport, calculated from the stored rides.
struct PassStats: Equatable {
    var rides = 0, days = 0
    var meters = 0.0, moving = 0.0, climb = 0.0
    var longest = 0.0, top = 0.0, leanLeft = 0.0, leanRight = 0.0, average = 0.0

    init(_ trips: [Trip], calendar: Calendar = .current) {
        rides = trips.count
        days = Set(trips.map { calendar.startOfDay(for: $0.start) }).count
        for t in trips {
            meters += t.meters; moving += t.moving; climb += t.climb
            longest = max(longest, t.meters); top = max(top, t.top)
            leanLeft = max(leanLeft, t.leanLeft); leanRight = max(leanRight, t.leanRight)
        }
        average = moving > 0 ? meters / moving : 0
    }
}

/// Stamps in the passport.
struct Stamp: Identifiable, Equatable {
    var id: String { title }
    var title: String
    var detail: String
    var icon: String
    /// 0 to 1, collected from 1.
    var progress: Double
    var done: Bool { progress >= 1 }

    static func all(_ trips: [Trip], calendar: Calendar = .current) -> [Stamp] {
        let s = PassStats(trips, calendar: calendar), km = s.meters / 1000
        func hour(_ t: Trip) -> Int { calendar.component(.hour, from: t.start) }
        let seasons = Set(trips.map { calendar.component(.month, from: $0.start) % 12 / 3 }).count
        let hill = trips.map(\.climb).max() ?? 0
        return [
            Stamp(title: tr("First ride"), detail: tr("The start is made"), icon: "flag.fill", progress: trips.isEmpty ? 0 : 1),
            Stamp(title: tr("Day trip"), detail: tr("100 km in one go"), icon: "road.lanes", progress: s.longest / 100_000),
            Stamp(title: tr("Long distance"), detail: tr("300 km in one go"), icon: "map.fill", progress: s.longest / 300_000),
            Stamp(title: tr("Run in"), detail: tr("1,000 km in total"), icon: "gauge.with.dots.needle.67percent", progress: km / 1000),
            Stamp(title: tr("Globetrotter"), detail: tr("5,000 km in total"), icon: "globe.europe.africa.fill", progress: km / 5000),
            Stamp(title: tr("Curve hunter"), detail: tr("30° lean angle"), icon: "point.topleft.down.to.point.bottomright.curvepath.fill", progress: max(s.leanLeft, s.leanRight) / 30),
            Stamp(title: tr("Summit climber"), detail: tr("1,000 m of climbing in one ride"), icon: "mountain.2.fill", progress: hill / 1000),
            Stamp(title: tr("Early bird"), detail: tr("Start before 7 am"), icon: "sunrise.fill", progress: trips.contains { (4..<7).contains(hour($0)) } ? 1 : 0),
            Stamp(title: tr("Night ride"), detail: tr("Start after 9 pm"), icon: "moon.stars.fill", progress: trips.contains { hour($0) >= 21 || hour($0) < 4 } ? 1 : 0),
            Stamp(title: tr("All year round"), detail: tr("Ridden in all four seasons"), icon: "leaf.fill", progress: Double(seasons) / 4),
        ]
    }
}
