// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A fixed way to follow: from a GPX file or an own ride.
struct Tour: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var line: [Coord]
    var added = Date()
    var length: Double { zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) } }

    /// The same way in the other direction.
    var reversed: Tour { Tour(name: name, line: line.reversed()) }
}

/// Reads tours from GPX files of other apps: tracks, otherwise routes, otherwise waypoints.
final class GPX: NSObject, XMLParserDelegate {
    private var tracks: [(name: String, line: [Coord])] = [], routes: [(name: String, line: [Coord])] = []
    private var points: [Coord] = []
    private var text = "", title = "", path: [String] = []

    static func read(_ d: Data, name: String) -> Tour? {
        let g = GPX(), x = XMLParser(data: d)
        x.delegate = g
        x.parse()
        // A broken end of the file does not matter as long as there are points.
        let tracks = g.tracks.filter { $0.line.count > 1 }, routes = g.routes.filter { $0.line.count > 1 }
        let found = tracks.isEmpty ? routes.max { $0.line.count < $1.line.count } : (tracks.count == 1 ? tracks[0].name : "", tracks.flatMap(\.line))
        let line = found?.line ?? g.points
        guard line.count > 1 else { return nil }
        let t = [found?.name ?? "", g.title, name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? tr("Tour")
        return Tour(name: t, line: thin(line))
    }

    /// At most one point every 15 m and 15,000 in total. That is enough for every road.
    static func thin(_ l: [Coord], step: Double = 15) -> [Coord] {
        guard let first = l.first, let last = l.last else { return [] }
        var out = [first]
        for c in l.dropFirst() where Geo.distance(out[out.count - 1], c) >= step { out.append(c) }
        if out.last != last { out.append(last) }
        return out.count > 15_000 ? thin(l, step: step * 1.5) : out
    }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let e = e.split(separator: ":").last.map(String.init) ?? e
        path.append(e)
        text = ""
        switch e {
        case "trk": tracks.append(("", []))
        case "rte": routes.append(("", []))
        case "trkpt", "rtept", "wpt", "rpt":
            guard let lat = a["lat"].flatMap(Double.init), let lon = a["lon"].flatMap(Double.init) else { return }
            let c = Coord(lat: lat, lon: lon)
            guard c.valid else { return }
            if e == "trkpt", !tracks.isEmpty { tracks[tracks.count - 1].line.append(c) } else if e == "wpt" { points.append(c) } else if !routes.isEmpty { routes[routes.count - 1].line.append(c) }
        default: break
        }
    }

    func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }

    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        path.removeLast()
        guard (e.split(separator: ":").last.map(String.init) ?? e) == "name" else { return }
        switch path.last {
        case "trk": if !tracks.isEmpty { tracks[tracks.count - 1].name = text }
        case "rte": if !routes.isEmpty { routes[routes.count - 1].name = text }
        case "metadata", "gpx": title = text
        default: break
        }
    }
}

extension Route {
    /// Route without instructions, straight from a line. Used when no map service can be reached.
    init(line: [Coord], name: String) {
        let length = zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
        func plain(_ t: Turn, _ i: Int) -> Maneuver { Maneuver(turn: t, index: i, street: "", toward: "", exit: nil, text: "", spoken: "", lanes: [], angle: 0) }
        // 55 km/h on average is typical for country roads.
        self.init(shape: line, maneuvers: [plain(.start, 0), plain(.destination, line.count - 1)], length: length, duration: length / 15.3, name: name)
    }

    /// The rest of the route from a point of its shape.
    func from(_ i: Int) -> Route {
        guard i > 0, i < shape.count - 1 else { return self }
        var r = self
        r.shape = Array(shape[i...])
        r.length = zip(r.shape, r.shape.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
        r.duration = length > 0 ? duration * r.length / length : 0
        r.maneuvers = maneuvers.filter { $0.index >= i && $0.turn != .start }.map { var m = $0; m.index -= i; return m }
        r.limits = limits.count == shape.count ? Array(limits[i...]) : []
        return r
    }

    /// This route, then `next`. The end of the first part is not an arrival.
    func then(_ next: Route) -> Route {
        guard !next.shape.isEmpty else { return self }
        var r = self
        let at = shape.count
        r.shape += next.shape
        r.length += next.length + (shape.last.map { Geo.distance($0, next.shape[0]) } ?? 0)
        r.duration += next.duration
        r.maneuvers = maneuvers.filter { $0.turn != .destination } + next.maneuvers.filter { $0.turn != .start }.map { var m = $0; m.index += at; return m }
        r.limits = limits.isEmpty && next.limits.isEmpty ? [] : (limits.count == at ? limits : [UInt8](repeating: 0, count: at)) + (next.limits.count == next.shape.count ? next.limits : [UInt8](repeating: 0, count: next.shape.count))
        r.name = next.name
        return r
    }

    /// Index of the point on the shape closest to a place, looking only from `first` on.
    func nearest(_ c: Coord, from first: Int = 0) -> (index: Int, distance: Double) {
        var best = (index: min(first, shape.count - 1), distance: Double.infinity)
        for i in max(0, first)..<max(first, shape.count) {
            let d = Geo.distance(shape[i], c)
            if d < best.distance { best = (i, d) }
        }
        return best
    }
}
