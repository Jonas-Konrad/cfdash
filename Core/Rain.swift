// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Weather forecast in steps of 15 minutes (Open-Meteo).
enum Rain {
    struct Slot: Equatable { var time: Double; var mm: Double; var temp: Double? }

    /// Place and the time you will be there (seconds from now).
    struct Stop { var coord: Coord; var after: Double }

    static func url(_ stops: [Stop]) -> String {
        // Two decimals (about 1 km) are enough, the service does not need to know the location any better.
        func list(_ v: (Coord) -> Double) -> String { stops.map { String(format: "%.2f", v($0.coord)) }.joined(separator: ",") }
        return "https://api.open-meteo.com/v1/forecast?latitude=\(list(\.lat))&longitude=\(list(\.lon))&minutely_15=precipitation,temperature_2m&forecast_minutely_15=9&timeformat=unixtime"
    }

    /// One place returns an object, several places a list.
    static func parse(_ data: Data) -> [[Slot]] {
        let o = try? JSONSerialization.jsonObject(with: data)
        let all = o as? [[String: Any]] ?? (o as? [String: Any]).map { [$0] } ?? []
        return all.map { p in
            guard let m = p["minutely_15"] as? [String: Any], let time = m["time"] as? [Double] else { return [] }
            let mm = m["precipitation"] as? [Any] ?? [], temp = m["temperature_2m"] as? [Any] ?? []
            return time.enumerated().map { i, t in
                Slot(time: t, mm: i < mm.count ? mm[i] as? Double ?? 0 : 0, temp: i < temp.count ? temp[i] as? Double : nil)
            }
        }
    }

    /// Minutes until the first rain on the way, 0 = it is raining now. Looks 90 minutes ahead.
    static func minutes(_ stops: [Stop], _ slots: [[Slot]], now: Double) -> Int? {
        guard !stops.isEmpty, stops.count == slots.count, let first = slots.first else { return nil }
        for s in first {
            // A value covers the 15 minutes before it.
            let from = s.time - 900 - now
            guard s.time > now, from < 5400 else { continue }
            let i = stops.indices.min { abs(stops[$0].after - max(0, from)) < abs(stops[$1].after - max(0, from)) } ?? 0
            if let hit = slots[i].first(where: { $0.time == s.time }), hit.mm >= 0.1 { return Int(max(0, from) / 60) }
        }
        return nil
    }
}
