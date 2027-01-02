// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

/// Vector tiles from OpenFreeMap (data: OpenStreetMap), stored on the iPhone.
/// For drawing they are converted once to CoreGraphics paths and kept in memory.
final class TileStore: @unchecked Sendable {
    static let shared = TileStore()
    static let maxZoom = 14
    /// Limits of the OpenFreeMap terms per download: 3000 tiles, 50 MB, 4 at a time.
    static let packTiles = 3000, packBytes = 50_000_000

    private let lock = NSLock()
    private let cache = NSCache<NSString, TilePaths>()
    private var loading: Set<TileID> = []
    private var failed: [TileID: Date] = [:]
    private let queue = OperationQueue()
    private let folder: URL
    /// New tile in memory: the map is redrawn.
    private(set) var version = 0

    init() {
        cache.countLimit = 90
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        var f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? f.setResourceValues(v)
        folder = f
    }

    private func key(_ t: TileID) -> NSString { "\(t.z)-\(t.x)-\(t.y)" as NSString }
    private func file(_ t: TileID) -> URL { folder.appendingPathComponent("\(t.z)-\(t.x)-\(t.y).pbf") }

    /// Tile that is available at once, otherwise a coarser substitute. Missing ones load in the background.
    func best(_ t: TileID) -> TilePaths? {
        if let hit = cache.object(forKey: key(t)) { return hit }
        load(t)
        var p = t
        while p.z > 6 {
            p = TileID(z: p.z - 1, x: p.x / 2, y: p.y / 2)
            if let hit = cache.object(forKey: key(p)) { return hit }
        }
        return nil
    }

    private func load(_ t: TileID) {
        lock.lock()
        let skip = loading.contains(t) || (failed[t].map { Date().timeIntervalSince($0) < 20 } ?? false)
        if !skip { loading.insert(t) }
        lock.unlock()
        if skip { return }
        queue.addOperation { [self] in
            if let d = try? Data(contentsOf: file(t)) { return finish(t, d) }
            Task {
                let d = try? await self.download(t)
                self.queue.addOperation { self.finish(t, d) }
            }
        }
    }

    /// Tiles for a still picture, at most four at a time. Tiles that cannot be loaded are missing in the result.
    func tiles(_ list: [TileID]) async -> [TilePaths] {
        var out: [TilePaths] = [], next = list.makeIterator()
        await withTaskGroup(of: TilePaths?.self) { g in
            func add() { if let t = next.next() { g.addTask { await self.tile(t) } } }
            for _ in 0..<4 { add() }
            for await t in g {
                if let t { out.append(t) }
                add()
            }
        }
        return out
    }

    private func tile(_ t: TileID) async -> TilePaths? {
        if let hit = cache.object(forKey: key(t)) { return hit }
        var data = try? Data(contentsOf: file(t))
        if data == nil { data = try? await download(t) }
        guard let data else { return nil }
        let paths = TilePaths(t, data)
        cache.setObject(paths, forKey: key(t))
        return paths
    }

    private func finish(_ t: TileID, _ data: Data?) {
        let paths = data.map { TilePaths(t, $0) }
        lock.lock()
        if let paths { cache.setObject(paths, forKey: key(t)); failed[t] = nil; version += 1 } else { failed[t] = Date() }
        loading.remove(t)
        lock.unlock()
    }

    // MARK: Load and store

    /// The tile address contains the date of the map data and changes about once a week.
    private func template() async throws -> String {
        let d = UserDefaults.standard
        if let t = d.string(forKey: "tileTemplate"), Date().timeIntervalSince1970 - d.double(forKey: "tileTemplateTime") < 5 * 86_400 { return t }
        do {
            let data = try await Net.get("https://tiles.openfreemap.org/planet")
            guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any], let t = (o["tiles"] as? [String])?.first else { throw Net.Failure.badReply }
            d.set(t, forKey: "tileTemplate")
            d.set(Date().timeIntervalSince1970, forKey: "tileTemplateTime")
            return t
        } catch {
            if let t = d.string(forKey: "tileTemplate") { return t }
            throw error
        }
    }

    private func download(_ t: TileID) async throws -> Data {
        let u = try await template().replacingOccurrences(of: "{z}", with: "\(t.z)").replacingOccurrences(of: "{x}", with: "\(t.x)").replacingOccurrences(of: "{y}", with: "\(t.y)")
        guard let url = URL(string: u) else { throw Net.Failure.badReply }
        let r = try await Net.fetch(URLRequest(url: url))
        // Empty tiles (sea) arrive as 204 or 404 and are stored empty.
        guard r.status == 200 || r.status == 204 || r.status == 404 else {
            UserDefaults.standard.removeObject(forKey: "tileTemplateTime")
            throw Net.Failure.badReply
        }
        let data = r.status == 200 ? r.data : Data()
        try? data.write(to: file(t), options: .atomic)
        return data
    }

    struct Progress { var done = 0, total = 0, bytes = 0, failed = 0 }

    /// Loads missing tiles, at most four at a time and within the limits of one download.
    func save(_ tiles: [TileID], progress: @escaping @Sendable (Progress) -> Void) async -> Progress {
        let missing = tiles.filter { !FileManager.default.fileExists(atPath: file($0).path) }
        var p = Progress(done: tiles.count - missing.count, total: tiles.count)
        var list = missing.prefix(Self.packTiles).makeIterator()
        await withTaskGroup(of: Int?.self) { g in
            func add() { if let t = list.next() { g.addTask { try? await self.download(t).count } } }
            for _ in 0..<4 { add() }
            for await n in g {
                if let n { p.done += 1; p.bytes += n } else { p.failed += 1 }
                progress(p)
                if Task.isCancelled || p.bytes > Self.packBytes || p.failed > 40 { break }
                add()
            }
            g.cancelAll()
        }
        return p
    }

    static func area(_ c: Coord, km: Double) -> [TileID] {
        let w = Geo.world(c), half = km * 1000 / Geo.metersPerWorld(c.lat)
        // From the inside out, so an interrupted download is still useful.
        return [8, 10, 12].flatMap { TileID.around(w, half: half, z: $0) } + TileID.around(w, half: half, z: maxZoom).sorted {
            func d(_ t: TileID) -> Double { let n = Double(1 << t.z); return hypot((Double(t.x) + 0.5) / n - w.x, (Double(t.y) + 0.5) / n - w.y) }
            return d($0) < d($1)
        }.filter { t in
            let n = Double(1 << t.z)
            return hypot((Double(t.x) + 0.5) / n - w.x, (Double(t.y) + 0.5) / n - w.y) < half + 1 / n
        }
    }

    static func corridor(_ shape: [Coord]) -> [TileID] {
        var seen = Set<TileID>(), out: [TileID] = []
        var last: Coord?
        for c in shape {
            if let l = last, Geo.distance(l, c) < 250 { continue }
            last = c
            let w = Geo.world(c), m = Geo.metersPerWorld(c.lat)
            for (z, half) in [(14, 700.0), (12, 3000), (10, 6000)] {
                for t in TileID.around(w, half: half / m, z: z) where seen.insert(t).inserted { out.append(t) }
            }
        }
        return out
    }

    func usage() -> (tiles: Int, bytes: Int) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return (files.count, files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) })
    }

    func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        cache.removeAllObjects()
        lock.lock(); version += 1; lock.unlock()
    }
}

struct MapLabel {
    enum Kind: Equatable { case city, town, village, shield(Country.Road), street, fuel }
    var kind: Kind
    var text: String
    var world: World
    var rank: Double
}

/// Finished paths of a tile in tile coordinates (0 to 4096).
final class TilePaths: @unchecked Sendable {
    enum Road: Int, CaseIterable { case path, track, service, minor, tertiary, secondary, primary, trunk, motorway }

    let id: TileID
    let wood = CGMutablePath(), grass = CGMutablePath(), town = CGMutablePath(), water = CGMutablePath()
    let river = CGMutablePath(), rail = CGMutablePath(), building = CGMutablePath(), border = CGMutablePath()
    var roads: [Road: CGMutablePath] = [:]
    var labels: [MapLabel] = []
    /// Roads with names, for "which road am I on".
    var named: [(name: String, line: [VectorTile.Point])] = []

    init(_ id: TileID, _ data: Data) {
        self.id = id
        var wanted: Set = ["landcover", "landuse", "park", "water", "waterway", "transportation", "transportation_name", "building", "place", "poi"]
        // Country borders only appear on the overview behind the rides.
        if id.z <= 10 { wanted.insert("boundary") }
        let tile = VectorTile(data, wanted: wanted)
        for (name, layer) in tile.layers {
            let k = 4096 / Double(layer.extent)
            for f in layer.features { add(name, f, k) }
        }
    }

    private func add(_ layer: String, _ f: VectorTile.Feature, _ k: Double) {
        let cls = f.props["class"]?.string ?? ""
        switch layer {
        case "landcover":
            if cls == "wood" { trace(f, wood, k, soft: false) } else if cls == "grass" || cls == "farmland" && id.z < 9 { trace(f, grass, k, soft: false) }
        case "park": break
        case "landuse":
            if ["residential", "commercial", "industrial", "retail", "suburb", "neighbourhood"].contains(cls) { trace(f, town, k, soft: false) }
        case "water": trace(f, water, k)
        case "waterway": if cls == "river" || cls == "canal" || id.z >= 13 { trace(f, river, k) }
        case "building": trace(f, building, k, soft: false)
        case "boundary": if f.props["admin_level"]?.number == 2, f.props["maritime"]?.number != 1 { trace(f, border, k) }
        case "transportation":
            guard f.type == 2 else { return }
            if cls == "rail" { trace(f, rail, k); return }
            guard let road = Self.road(cls, ramp: f.props["ramp"]?.number == 1) else { return }
            let path = roads[road] ?? { let p = CGMutablePath(); roads[road] = p; return p }()
            trace(f, path, k)
        case "transportation_name": name(f, cls, k)
        case "place": place(f, cls, k)
        case "poi":
            if cls == "fuel", let p = f.parts.first?.first { labels.append(MapLabel(kind: .fuel, text: "", world: world(p, k), rank: 40)) }
        default: break
        }
    }

    private static func road(_ c: String, ramp: Bool) -> Road? {
        switch c {
        case "motorway": return ramp ? .secondary : .motorway
        case "trunk": return ramp ? .secondary : .trunk
        case "primary": return ramp ? .tertiary : .primary
        case "secondary": return .secondary
        case "tertiary": return .tertiary
        case "minor", "raceway", "busway": return .minor
        case "service": return .service
        case "track": return .track
        case "path": return .path
        default: return nil
        }
    }

    /// `soft`: bends become curves instead of short straight pieces. Areas on land keep their
    /// edges, otherwise gaps would open where a wood, a meadow and a village share a border.
    private func trace(_ f: VectorTile.Feature, _ path: CGMutablePath, _ k: Double, soft: Bool = true) {
        let area = f.type == 3
        for part in f.parts where part.count > 1 {
            var last = part[0], line = [CGPoint(x: Double(last.x) * k, y: Double(last.y) * k)]
            for (i, p) in part.enumerated().dropFirst() where abs(p.x - last.x) + abs(p.y - last.y) > 3 || i == part.count - 1 {
                line.append(CGPoint(x: Double(p.x) * k, y: Double(p.y) * k))
                last = p
            }
            path.move(to: line[0])
            let size = 4096.0, bends = soft ? Smooth.bends(line, closed: area, tile: size) : []
            for i in 1..<line.count {
                let a = line[i - 1], b = line[i]
                // The neighbouring tile draws what lies completely beyond the edge.
                if !area, max(a.x, b.x) < 0 || max(a.y, b.y) < 0 || Double(min(a.x, b.x)) > size || Double(min(a.y, b.y)) > size { path.move(to: b); continue }
                if soft, let c = bends[i - 1] { path.addCurve(to: b, control1: c.a, control2: c.b) } else { path.addLine(to: b) }
            }
            if area { path.closeSubpath() }
        }
    }

    private func world(_ p: VectorTile.Point, _ k: Double) -> World {
        let n = Double(1 << id.z)
        return World(x: (Double(id.x) + Double(p.x) * k / 4096) / n, y: (Double(id.y) + Double(p.y) * k / 4096) / n)
    }

    /// The name as it stands on local road signs, in Latin script where the country uses another one.
    private static func local(_ f: VectorTile.Feature) -> String? { f.props["name:latin"]?.string ?? f.props["name"]?.string }

    private func name(_ f: VectorTile.Feature, _ cls: String, _ k: Double) {
        guard let line = f.parts.max(by: { $0.count < $1.count }), line.count > 1 else { return }
        let ref = f.props["ref"]?.string ?? "", text = Self.local(f) ?? ""
        let shown = [ref.replacingOccurrences(of: ";", with: " / "), text].filter { !$0.isEmpty }.joined(separator: " · ")
        if id.z >= 13, !shown.isEmpty, cls != "path", cls != "rail" { for l in f.parts { named.append((shown, l)) } }
        let mid = line[line.count / 2]
        guard mid.x >= 0, mid.y >= 0, Double(mid.x) * k <= 4096, Double(mid.y) * k <= 4096 else { return }
        if !ref.isEmpty, ["motorway", "trunk", "primary", "secondary"].contains(cls) {
            let first = String(ref.split(separator: ";").first ?? "")
            labels.append(MapLabel(kind: .shield(cls == "motorway" ? .motorway : cls == "secondary" ? .other : .main), text: first, world: world(mid, k), rank: cls == "motorway" ? 20 : 25))
        }
        if id.z >= 14, !text.isEmpty, ["primary", "secondary", "tertiary", "minor", "trunk"].contains(cls) {
            labels.append(MapLabel(kind: .street, text: text, world: world(mid, k), rank: cls == "minor" ? 60 : 50))
        }
    }

    private func place(_ f: VectorTile.Feature, _ cls: String, _ k: Double) {
        guard let p = f.parts.first?.first, let text = Self.local(f) else { return }
        let rank = f.props["rank"]?.number ?? 15
        switch cls {
        case "city": labels.append(MapLabel(kind: .city, text: text, world: world(p, k), rank: rank / 10))
        case "town": labels.append(MapLabel(kind: .town, text: text, world: world(p, k), rank: 5 + rank / 10))
        case "village", "suburb", "hamlet", "quarter": labels.append(MapLabel(kind: .village, text: text, world: world(p, k), rank: 30 + rank / 10))
        default: break
        }
    }

    /// Name of the road under the position, at most 25 m away.
    func street(at w: World, metersPerWorld m: Double) -> String? {
        let n = Double(1 << id.z), x = (w.x * n - Double(id.x)) * 4096, y = (w.y * n - Double(id.y)) * 4096
        let limit = 25 / m * n * 4096
        var best = (limit, nil as String?)
        for (name, line) in named {
            for (a, b) in zip(line, line.dropFirst()) {
                let ax = Double(a.x) - x, ay = Double(a.y) - y, dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                let len = dx * dx + dy * dy, t = len > 0 ? min(1, max(0, -(ax * dx + ay * dy) / len)) : 0
                let d = hypot(ax + t * dx, ay + t * dy)
                if d < best.0 { best = (d, name) }
            }
        }
        return best.1
    }
}
