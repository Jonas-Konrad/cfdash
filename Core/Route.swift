// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum Turn: String, Codable {
    case start, straight, slightRight, right, sharpRight, uturnRight, uturnLeft, sharpLeft, left, slightLeft
    case keepRight, keepLeft, exitRight, exitLeft, merge, roundabout, ferry, destination

    /// Numbers from the Valhalla documentation (maneuver.type).
    init(valhalla n: Int) {
        switch n {
        case 1, 2, 3: self = .start
        case 4, 5, 6: self = .destination
        case 9: self = .slightRight
        case 10: self = .right
        case 11: self = .sharpRight
        case 12: self = .uturnRight
        case 13: self = .uturnLeft
        case 14: self = .sharpLeft
        case 15: self = .left
        case 16: self = .slightLeft
        case 18, 20: self = .exitRight
        case 19, 21: self = .exitLeft
        case 23: self = .keepRight
        case 24: self = .keepLeft
        case 25, 37, 38: self = .merge
        case 26, 27: self = .roundabout
        case 28, 29: self = .ferry
        default: self = .straight
        }
    }
}

struct Lane: Codable, Equatable {
    /// Bit mask of the arrows: 2 straight, 4 sharp left, 8 left, 16 slight left, 32 slight right, 64 right, 128 sharp right, 256 U-turn.
    var directions: Int
    var use: Bool
}

struct Maneuver: Codable, Equatable {
    var turn: Turn
    var index: Int
    var street: String
    var toward: String
    var exit: Int?
    var text: String
    var spoken: String
    var lanes: [Lane]
    /// Direction of the roundabout exit, 0 = straight on, positive = right.
    var angle: Double
}

struct Route: Codable, Equatable {
    var shape: [Coord]
    var maneuvers: [Maneuver]
    var length: Double
    var duration: Double
    var name: String
    /// Speed limit per shape point in km/h, 0 = unknown, 255 = unlimited.
    var limits: [UInt8] = []

    /// Degrees of direction change per kilometre: a rough measure of how twisty a route is.
    var curviness: Double {
        guard length > 500 else { return 0 }
        var sum = 0.0, anchor = shape[0], last: Double?
        for p in shape.dropFirst() where Geo.distance(anchor, p) >= 25 {
            let b = Geo.bearing(anchor, p)
            if let l = last { let t = abs(Geo.turn(l, b)); if t < 100 { sum += t } }
            last = b
            anchor = p
        }
        return sum / (length / 1000)
    }
}

enum RouteStyle: String, Codable, CaseIterable, Identifiable {
    // The raw values are stored in the settings.
    case fast, eco, noMotorway, curvy, curviest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .fast: return tr("Fastest")
        case .eco: return tr("Most efficient")
        case .noMotorway: return tr("No motorways")
        case .curvy: return tr("Twisty")
        case .curviest: return tr("As twisty as possible")
        }
    }
    var icon: String {
        switch self {
        case .fast: return "bolt.fill"
        case .eco: return "leaf.fill"
        case .noMotorway: return "road.lanes"
        case .curvy: return "point.topleft.down.to.point.bottomright.curvepath"
        case .curviest: return "scribble.variable"
        }
    }
}

enum Valhalla {
    /// Public server of FOSSGIS e.V. for fair, non-commercial use. A heavily used fork should run its own.
    static let base = "https://valhalla1.openstreetmap.de"

    /// Language of the turn instructions, for every translation the app may get one day.
    static var language: String {
        ["de": "de-DE", "fr": "fr-FR", "it": "it-IT", "es": "es-ES", "nl": "nl-NL", "pl": "pl-PL", "cs": "cs-CZ", "da": "da-DK", "sv": "sv-SE", "pt": "pt-PT",
         "hu": "hu-HU", "sl": "sl-SI", "ro": "ro-RO", "el": "el-GR", "bg": "bg-BG", "nb": "nb-NO", "sk": "sk-SK", "ca": "ca-ES"][Language.shared.code] ?? "en-US"
    }

    static func routeBody(stops: [Stop], heading: Double?, style: RouteStyle, avoidTolls: Bool) -> [String: Any] {
        var options: [String: Any] = ["use_tolls": avoidTolls ? 0 : 0.5]
        switch style {
        case .fast: options["use_highways"] = 1
        // Shorter roads win, even if they take a little longer.
        case .eco: options["use_highways"] = 0.5; options["use_distance"] = 0.4
        case .curvy, .curviest: options["use_highways"] = 0; options["use_curvature"] = 1
        case .noMotorway: options["use_highways"] = 0
        }
        let last = stops.count - 1
        let locations: [[String: Any]] = stops.enumerated().compactMap { i, s in
            guard let c = s.coord else { return nil }
            var l: [String: Any] = ["lat": c.lat, "lon": c.lon, "type": i == 0 || i == last || !s.via ? "break" : "via"]
            if let r = s.radius, i > 0, i < last { 
                // Otherwise the place may end up on a forest track or in a dead end.
                l["type"] = "through"; l["radius"] = r
                if r > 500 { l["search_filter"] = ["min_road_class": "tertiary"] }
            }
            if i == 0, let heading { l["heading"] = Int(heading); l["heading_tolerance"] = 60 }
            return l
        }
        var body: [String: Any] = [
            "locations": locations, "costing": "motorcycle", "costing_options": ["motorcycle": options],
            "language": language, "units": Units.miles ? "miles" : "kilometers", "turn_lanes": true,
        ]
        if stops.count == 2 { body["alternates"] = 2 }
        return body
    }

    /// Turn instructions for a given line.
    static func traceBody(_ line: [Coord]) -> [String: Any] {
        ["encoded_polyline": Geo.encodePolyline(line), "costing": "motorcycle", "shape_match": "map_snap",
         "language": language, "units": Units.miles ? "miles" : "kilometers", "turn_lanes": true]
    }

    static func parse(_ data: Data) -> [Route] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let trips = [root["trip"] as? [String: Any]] + ((root["alternates"] as? [[String: Any]]) ?? []).map { $0["trip"] as? [String: Any] }
        return trips.compactMap { $0.flatMap(route) }
    }

    private static func route(_ trip: [String: Any]) -> Route? {
        var shape: [Coord] = [], maneuvers: [Maneuver] = [], seconds = 0.0, roads: [String: Double] = [:]
        let legs = trip["legs"] as? [[String: Any]] ?? []
        for (n, leg) in legs.enumerated() {
            let part = Geo.decodePolyline(leg["shape"] as? String ?? "")
            guard part.count > 1 else { continue }
            let offset = shape.isEmpty ? 0 : shape.count - 1
            shape += shape.isEmpty ? part[...] : part.dropFirst()
            seconds += (leg["summary"] as? [String: Any])?["time"] as? Double ?? 0
            for m in leg["maneuvers"] as? [[String: Any]] ?? [] {
                // The road number or name with the longest share names the route.
                if let s = (m["street_names"] as? [String])?.first { roads[s, default: 0] += m["length"] as? Double ?? 0 }
                let turn = Turn(valhalla: m["type"] as? Int ?? 0)
                // The end of a leg is a stopover, its restart is not an instruction.
                if n > 0, turn == .start { continue }
                let i = offset + min(part.count - 1, m["begin_shape_index"] as? Int ?? 0)
                let end = offset + min(part.count - 1, m["end_shape_index"] as? Int ?? 0)
                // Roundabout: the exit belongs to the instruction for entering.
                if m["type"] as? Int == 27, let e = maneuvers.indices.last, maneuvers[e].turn == .roundabout {
                    if let s = names(m).first { maneuvers[e].street = s }
                    maneuvers[e].angle = angle(shape, maneuvers[e].index, i)
                    continue
                }
                let sign = m["sign"] as? [String: Any]
                let lanes = (m["lanes"] as? [[String: Any]] ?? []).map {
                    Lane(directions: $0["directions"] as? Int ?? 0, use: (($0["active"] ?? $0["valid"]) as? Int ?? 0) != 0)
                }
                maneuvers.append(Maneuver(
                    turn: turn, index: i, street: names(m).first ?? "", toward: signText(sign, "exit_toward_elements"),
                    exit: m["roundabout_exit_count"] as? Int, text: m["instruction"] as? String ?? "",
                    spoken: m["verbal_pre_transition_instruction"] as? String ?? m["instruction"] as? String ?? "",
                    lanes: lanes.contains { $0.use } && lanes.count > 1 ? lanes : [],
                    angle: turn == .roundabout ? angle(shape, i, end) : 0))
            }
        }
        guard shape.count > 1 else { return nil }
        let length = zip(shape, shape.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
        return Route(shape: shape, maneuvers: maneuvers, length: length, duration: seconds, name: roads.max { $0.value < $1.value }?.key ?? "")
    }

    private static func names(_ m: [String: Any]) -> [String] {
        (m["begin_street_names"] as? [String]) ?? (m["street_names"] as? [String]) ?? []
    }

    private static func signText(_ sign: [String: Any]?, _ key: String) -> String {
        ((sign?[key] as? [[String: Any]]) ?? []).prefix(2).compactMap { $0["text"] as? String }.joined(separator: ", ")
    }

    private static func angle(_ s: [Coord], _ a: Int, _ b: Int) -> Double {
        guard a > 0, b + 1 < s.count else { return 0 }
        return Geo.turn(Geo.bearing(s[a - 1], s[a]), Geo.bearing(s[b], s[b + 1]))
    }

    // MARK: Speed limits along the route

    static func limitBody(_ shape: ArraySlice<Coord>) -> [String: Any] {
        ["encoded_polyline": Geo.encodePolyline(Array(shape)), "costing": "motorcycle", "shape_match": "walk_or_snap",
         "filters": ["action": "include", "attributes": ["edge.speed_limit", "edge.speed", "edge.density", "edge.begin_shape_index", "edge.end_shape_index", "shape"]]]
    }

    /// Maps the limits in the answer back to our own route by the nearest points.
    static func applyLimits(_ data: Data, to limits: inout [UInt8], shape: [Coord], range: Range<Int>) {
        var pace: [UInt8] = []
        applyLimits(data, to: &limits, pace: &pace, shape: shape, range: range)
    }

    /// Also fills the legal speed for rating bends: the limit, otherwise the usual speed of the road.
    static func applyLimits(_ data: Data, to limits: inout [UInt8], pace: inout [UInt8], shape: [Coord], range: Range<Int>) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let edges = root["edges"] as? [[String: Any]], let text = root["shape"] as? String else { return }
        let matched = Geo.decodePolyline(text)
        guard matched.count > 1 else { return }
        var perPoint = [(limit: UInt8, pace: UInt8)](repeating: (0, 0), count: matched.count)
        for e in edges {
            guard let a = e["begin_shape_index"] as? Int, let b = e["end_shape_index"] as? Int, a >= 0, a < b, b < matched.count else { continue }
            let v = limit(e["speed_limit"]), usual = limit(e["speed"]), legal = v == 0 ? usual : v
            let town = legal > 0 && legal <= 50 && (e["density"] as? Double ?? 0) >= 7
            for i in a..<b { perPoint[i] = (v, town ? Curves.town : legal) }
        }
        perPoint[matched.count - 1] = perPoint[matched.count - 2]
        var j = 0
        for i in range {
            var best = (Double.infinity, j)
            for k in j..<min(matched.count, j + 60) {
                let d = Geo.distance(shape[i], matched[k])
                if d < best.0 { best = (d, k) }
            }
            if best.0 < 40 {
                j = best.1
                limits[i] = perPoint[j].limit
                if pace.count == shape.count { pace[i] = perPoint[j].pace }
            }
        }
    }

    static func limit(_ v: Any?) -> UInt8 {
        if let s = v as? String { return s == "unlimited" ? 255 : 0 }
        guard let n = v as? Double, n > 0 else { return 0 }
        return n >= 200 ? 255 : UInt8(n.rounded())
    }

    /// Answer of /locate: limit and road name right under the position.
    static func parseLocate(_ data: Data, heading: Double) -> UInt8? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let edges = list.first?["edges"] as? [[String: Any]] else { return nil }
        let best = edges.min { score($0, heading) < score($1, heading) }
        return (best?["edge_info"] as? [String: Any]).map { limit($0["speed_limit"]) }
    }

    private static func score(_ e: [String: Any], _ heading: Double) -> Double {
        let d = e["distance"] as? Double ?? 50
        let t = (e["heading"] as? Double).map { abs(Geo.turn($0, heading)) } ?? 45
        return d + min(t, 180 - t) / 5
    }
}
