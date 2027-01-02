// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct Stop: Codable, Equatable {
    var name: String
    var coord: Coord?
    /// Pass through only, no stop (dragged via points in Google Maps).
    var via = false
    /// Only leads the route through this area: any road within this many metres will do.
    var radius: Int?
}

/// Reads destinations and routes from shared links of Google Maps, Apple Maps, Waze and geo:.
enum MapLink {
    /// `stops` without a start: the ride always begins at your own position.
    struct Result: Equatable {
        var stops: [Stop]
        var avoidHighways = false
        var avoidTolls = false
    }

    enum Parsed: Equatable {
        case route(Result)
        /// Short link that has to be resolved over the network first.
        case short(URL)
        case none
    }

    static func firstURL(in text: String) -> URL? {
        for word in text.components(separatedBy: .whitespacesAndNewlines) {
            let l = word.lowercased()
            if l.hasPrefix("http") || l.hasPrefix("geo:") || l.hasPrefix("comgooglemaps") || l.hasPrefix("maps:") {
                return URL(string: word) ?? word.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:))
            }
        }
        return nil
    }

    static func parse(_ url: URL) -> Parsed {
        let host = (url.host ?? "").lowercased(), scheme = (url.scheme ?? "").lowercased()
        if scheme == "geo" { return geo(url) }
        let q = Query(url)
        if host.hasPrefix("consent."), let next = q["continue"], let u = URL(string: next) { return parse(u) }
        if host == "maps.app.goo.gl" || host == "goo.gl" || host == "g.co" || host.hasSuffix("maps.apple") {
            // Some short links already carry the destination in the "link" parameter.
            if let link = q["link"], let u = URL(string: link), u.host != url.host { return parse(u) }
            return .short(url)
        }
        if host == "maps.apple.com" || scheme == "maps" { return apple(url, q) }
        if host.hasSuffix("waze.com") || scheme == "waze" { return waze(q) }
        let isGoogle = host.split(separator: ".").contains("google") || scheme.hasPrefix("comgooglemaps")
        return isGoogle ? google(url, q) : .none
    }

    // MARK: Google

    private static func google(_ url: URL, _ q: Query) -> Parsed {
        let path = url.absoluteString.components(separatedBy: "?")[0].components(separatedBy: "/").map(clean)
        if let d = path.firstIndex(of: "dir"), q["destination"] == nil {
            var names: [String] = [], data = ""
            for p in path[(d + 1)...] {
                if p.hasPrefix("@") { continue }
                if p.hasPrefix("data=") { data = String(p.dropFirst(5)); break }
                if p.hasPrefix("am=") { continue }
                names.append(p)
            }
            while names.count > 1, names.last == "" { names.removeLast() }
            if data.isEmpty, let d = q["data"] { data = d }
            let stops = googleStops(names, data, q["geocode"])
            // "!2m…!1b1": avoiding motorways and tolls are separate switches in the data.
            return result(stops, highways: data.contains("!2m1!1b1") || data.contains("!2m2!1b1"), tolls: data.contains("!2b1"))
        }
        if let dest = q["daddr"] ?? q["destination"] {
            var parts = dest.components(separatedBy: " to:").flatMap { $0.components(separatedBy: "+to:") }
            if let w = q["waypoints"] { parts = w.components(separatedBy: "|").map { $0.replacingOccurrences(of: "via:", with: "") } + parts }
            var stops = parts.map(stop)
            // geocode contains start and destinations in order as encoded coordinates.
            let codes = (q["geocode"] ?? "").components(separatedBy: CharacterSet(charactersIn: ";,")).map(geocode)
            if codes.count >= stops.count {
                for (i, c) in codes.suffix(stops.count).enumerated() where stops[i].coord == nil { stops[i].coord = c }
            }
            let flags = q["dirflg"] ?? ""
            let avoid = q["avoid"] ?? ""
            return result(stops, highways: flags.contains("h") || avoid.contains("highways"), tolls: flags.contains("t") || avoid.contains("tolls"))
        }
        if let i = path.firstIndex(of: "place"), i + 1 < path.count {
            let all = path.joined(separator: "/")
            var s = stop(path[i + 1])
            s.coord = pair(all, #"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)"#) ?? s.coord ?? pair(all, #"@(-?\d+\.\d+),(-?\d+\.\d+)"#)
            return result([s])
        }
        if let i = path.firstIndex(of: "search"), i + 1 < path.count, !path[i + 1].isEmpty { return result([stop(path[i + 1])]) }
        if let text = q["q"] ?? q["query"] { return result([stop(text)]) }
        if let c = pair(url.absoluteString, #"@(-?\d+\.\d+),(-?\d+\.\d+)"#) { return result([Stop(name: tr("Point on the map"), coord: c)]) }
        return .none
    }

    /// The names are in the path, the coordinates in the data part: "!1d<longitude>!2d<latitude>", dragged points in "!3m4!1m2!1d…".
    private static func googleStops(_ names: [String], _ data: String, _ geo: String?) -> [Stop] {
        var stops = names.map(stop)
        let found = matches(data, #"(!3m\d+!1m2)?!1d(-?\d+\.\d+)!2d(-?\d+\.\d+)"#).compactMap { g -> (via: Bool, coord: Coord)? in
            guard let lon = Double(g[2]), let lat = Double(g[3]) else { return nil }
            return (!g[1].isEmpty, Coord(lat: lat, lon: lon))
        }
        let fixed = found.filter { !$0.via }
        // Without its own coordinate in the path, "My location" is missing in the data too.
        let open = stops.indices.filter { stops[$0].coord == nil && !stops[$0].name.isEmpty }
        let target = fixed.count == open.count ? open : fixed.count == stops.count ? Array(stops.indices) : fixed.count < open.count ? Array(open.suffix(fixed.count)) : []
        for (i, f) in zip(target, fixed) { stops[i].coord = f.coord }
        // Sort dragged points back in between the fixed stops.
        guard found.contains(where: { $0.via }), fixed.count == target.count, !target.isEmpty else { return Array(stops.dropFirst()) }
        var inserts: [(after: Int, stop: Stop)] = [], n = -1
        for f in found {
            if f.via { inserts.append((n < 0 ? 0 : target[min(n, target.count - 1)], Stop(name: "", coord: f.coord, via: true))) } else { n += 1 }
        }
        for ins in inserts.reversed() { stops.insert(ins.stop, at: min(ins.after + 1, max(1, stops.count - 1))) }
        return Array(stops.dropFirst())
    }

    /// "geocode=F…": Base64 with two fixed-point numbers (latitude after 0x15, longitude after 0x1d, millionths of a degree).
    static func geocode(_ text: String) -> Coord? {
        var t = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        t += String(repeating: "=", count: (4 - t.count % 4) % 4)
        guard let d = Data(base64Encoded: t).map([UInt8].init), d.count >= 10, d[0] == 0x15, d[5] == 0x1d else { return nil }
        func int(_ i: Int) -> Double { Double(Int32(bitPattern: UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24)) / 1e6 }
        let c = Coord(lat: int(1), lon: int(6))
        return c.valid ? c : nil
    }

    // MARK: Apple, Waze, geo

    private static func apple(_ url: URL, _ q: Query) -> Parsed {
        let avoid = q["avoid"] ?? ""
        if let d = q["destination"] ?? q["daddr"] {
            return result(q.all("waypoint").map(stop) + [stop(d)], highways: avoid.contains("highways"), tolls: avoid.contains("tolls"))
        }
        let coord = (q["coordinate"] ?? q["ll"] ?? q["sll"]).flatMap(coordinate)
        let name = q["name"] ?? q["q"] ?? q["query"] ?? q["address"]
        guard coord != nil || name != nil else { return .none }
        var s = stop(name ?? tr("Point on the map"))
        s.coord = coord ?? s.coord
        return result([s])
    }

    private static func waze(_ q: Query) -> Parsed {
        let c = (q["ll"] ?? q["latlng"] ?? q["to"]?.replacingOccurrences(of: "ll.", with: "")).flatMap(coordinate)
        guard c != nil || q["q"] != nil else { return .none }
        return result([Stop(name: q["q"] ?? tr("Point on the map"), coord: c)])
    }

    private static func geo(_ url: URL) -> Parsed {
        let text = url.absoluteString.dropFirst(4)
        let parts = text.components(separatedBy: "?")
        let label = parts.count > 1 ? Query(items: parts[1])["q"] : nil
        var s = stop(label ?? parts[0])
        if let c = coordinate(parts[0]) { s.coord = c }
        return result([s])
    }

    // MARK: Helpers

    private static func result(_ stops: [Stop], highways: Bool = false, tolls: Bool = false) -> Parsed {
        let good = stops.filter { $0.coord != nil || !$0.name.isEmpty }
        return good.isEmpty ? .none : .route(Result(stops: good, avoidHighways: highways, avoidTolls: tolls))
    }

    private static func stop(_ text: String) -> Stop {
        if let c = coordinate(text) { return Stop(name: tr("Point on the map"), coord: c) }
        return Stop(name: text.trimmingCharacters(in: .whitespaces), coord: nil)
    }

    static func coordinate(_ text: String) -> Coord? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let g = matches(t, #"^(?:loc:)?(-?\d{1,2}(?:\.\d+)?)[, ]+(-?\d{1,3}(?:\.\d+)?)(?:[ (].*)?$"#).first,
              let lat = Double(g[1]), let lon = Double(g[2]) else { return nil }
        let c = Coord(lat: lat, lon: lon)
        return c.valid ? c : nil
    }

    private static func pair(_ text: String, _ pattern: String) -> Coord? {
        guard let g = matches(text, pattern).first, let lat = Double(g[1]), let lon = Double(g[2]) else { return nil }
        return Coord(lat: lat, lon: lon)
    }

    private static func matches(_ text: String, _ pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    private static func clean(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "+", with: " ")
        return t.removingPercentEncoding ?? t
    }

    struct Query {
        private var items: [(String, String)] = []
        init(_ url: URL) {
            let text = url.absoluteString
            self.init(items: text.firstIndex(of: "?").map { String(text[text.index(after: $0)...]) } ?? "")
        }
        init(items text: String) {
            items = text.components(separatedBy: "#")[0].components(separatedBy: "&").map {
                let kv = $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                return (kv[0].lowercased(), kv.count > 1 ? MapLink.clean(kv[1]) : "")
            }
        }
        subscript(_ key: String) -> String? { items.first { $0.0 == key && !$0.1.isEmpty }?.1 }
        func all(_ key: String) -> [String] { items.filter { $0.0 == key && !$0.1.isEmpty }.map(\.1) }
    }
}
