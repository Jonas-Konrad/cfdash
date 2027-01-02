// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreLocation
import Foundation

/// Records rides. Everything stays on the iPhone until you share a ride yourself.
@MainActor
final class RideStore: ObservableObject {
    @Published private(set) var rides: [Ride] = []
    @Published private(set) var trip = Trip()
    private var points: [RidePoint] = []
    private var last: Fix?
    private var peak = 0.0
    private var outlines: [Date: (end: Date, line: [Coord])] = [:]
    private var naming = false
    private var lastMove = Date.distantPast
    private var saved = Date()
    private let folder: URL

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("rides", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        rides = (try? JSONDecoder().decode([Ride].self, from: Data(contentsOf: folder.appendingPathComponent("rides.json")))) ?? []
        // Short break or app restart: the same ride continues.
        if let r = rides.first, Date().timeIntervalSince(r.end) < 2 * 3600 {
            trip = r.trip
            points = load(r)
            lastMove = r.end
        }
    }

    func add(_ f: Fix, lean: (left: Double, right: Double)) {
        defer { last = f }
        guard f.accuracy < 40 else { return }
        if f.speed > 2, Date().timeIntervalSince(lastMove) > 2 * 3600 {
            finish()
            trip = Trip()
            points = []
        }
        guard let l = last, f.time > l.time else { return }
        let dt = f.time.timeIntervalSince(l.time), d = Geo.distance(l.coord, f.coord)
        trip.add(meters: d, seconds: dt, speed: f.speed, lean: lean, altitude: f.altitude)
        let l1 = lean.right >= lean.left ? lean.right : -lean.left
        if abs(l1) > abs(peak) { peak = l1 }
        if f.speed > 1.5 {
            lastMove = Date()
            if points.last.map({ Geo.distance($0.c, f.coord) > 15 }) ?? true {
                points.append(RidePoint(c: f.coord, t: f.time, v: f.speed, h: f.altitude, l: peak))
                peak = 0
            }
        }
        let t = trip
        DashHub.shared.update { $0.trip = t }
        if Date().timeIntervalSince(saved) > 60 { finish() }
    }

    /// Saves the current state. Rides below 300 m are not kept.
    func finish() {
        saved = Date()
        guard trip.meters > 300, let end = points.last?.t else { return }
        let r = Ride(trip: trip, end: end, from: rides.first { $0.id == trip.start }?.from)
        rides.removeAll { $0.id == r.id }
        rides.insert(r, at: 0)
        try? JSONEncoder().encode(points).write(to: file(r), options: .atomic)
        index()
    }

    func reset() {
        finish()
        trip = Trip()
        points = []
        DashHub.shared.update { $0.trip = Trip() }
    }

    func delete(_ at: IndexSet) {
        for i in at { try? FileManager.default.removeItem(at: file(rides[i])) }
        rides.remove(atOffsets: at)
        index()
    }

    func delete(_ r: Ride) { if let i = rides.firstIndex(where: { $0.id == r.id }) { delete([i]) } }

    /// Start and end place for rides without a name, looked up with Apple. The name is then stored in the file.
    func nameRides() async {
        guard !naming else { return }
        naming = true
        defer { naming = false }
        for r in rides.prefix(20) where r.to == nil && Date().timeIntervalSince(r.end) > 300 {
            let p = load(r)
            guard let a = p.first?.c, let b = p.last?.c else { continue }
            guard let to = await town(b) else { return }
            let from = r.from != nil ? r.from : Geo.distance(a, b) < 1500 ? to : await town(a)
            guard let i = rides.firstIndex(where: { $0.id == r.id && $0.end == r.end }) else { continue }
            rides[i].from = from
            rides[i].to = to
            index()
        }
    }

    private func town(_ c: Coord) async -> String? {
        let m = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.lat, longitude: c.lon)).first
        return m?.subLocality.flatMap { m?.locality == nil ? $0 : nil } ?? m?.locality ?? m?.name
    }

    /// Simplified lines of all rides for the passport, at most 320 points per ride.
    func lines(_ list: [Ride]) async -> [[Coord]] {
        var out: [[Coord]] = []
        for r in list {
            if let o = outlines[r.id], o.end == r.end { out.append(o.line); continue }
            let url = file(r)
            let line = await Task.detached { () -> [Coord] in
                let p = (try? JSONDecoder().decode([RidePoint].self, from: Data(contentsOf: url))) ?? []
                let step = max(1, p.count / 320)
                return p.enumerated().filter { $0.offset % step == 0 || $0.offset == p.count - 1 }.map(\.element.c)
            }.value
            outlines[r.id] = (r.end, line)
            out.append(line)
        }
        return out
    }

    /// Invented rides on real roads for the screenshot test. Without internet the lines are invented too.
    func seed() async {
        guard rides.isEmpty else { return }
        let corvara = Coord(lat: 46.5506, lon: 11.8735), bolzano = Coord(lat: 46.4983, lon: 11.3548), merano = Coord(lat: 46.6696, lon: 11.1594), cortina = Coord(lat: 46.5405, lon: 12.1357)
        let arabba = Coord(lat: 46.4970, lon: 11.8740), giau = Coord(lat: 46.4826, lon: 12.0533), fedaia = Coord(lat: 46.4560, lon: 11.8890), vipiteno = Coord(lat: 46.8930, lon: 11.4330)
        let plan: [(String, String, [Coord], Int)] = [("Corvara", "Bolzano", [corvara, bolzano], 8), ("Bolzano", "Merano", [bolzano, merano], 14), ("Corvara", "Cortina d’Ampezzo", [corvara, cortina], 13),
            ("Arabba", "Corvara", [arabba, fedaia, giau, cortina, corvara], 9), ("Merano", "Corvara", [merano, vipiteno, corvara], 15)]
        for (n, p) in plan.enumerated() {
            let start = Calendar.current.date(byAdding: .day, value: -9 * (n + 1), to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(Double(p.3) * 3600)
            let stops = p.2.map { Stop(name: "", coord: $0, via: true) }
            await Pace.shared.wait()
            let road = (try? await Net.post(Valhalla.base + "/route", json: Valhalla.routeBody(stops: stops, heading: nil, style: .noMotorway, avoidTolls: true))).flatMap { Valhalla.parse($0).first?.shape }
            let path = Self.even(road ?? p.2, step: 60)
            var list: [RidePoint] = [], t = Trip(), time = start
            t.start = start
            for (i, c) in path.enumerated() {
                let x = Double(i), v = 19 + 6 * sin(x / 37) - 3 * abs(sin(x / 8))
                time += 60 / v
                let l = 25 * cos(x / 8) + 9 * cos(x / 23), h = 820 + 330 * sin(x / Double(path.count) * 5) + 25 * sin(x / 19)
                list.append(RidePoint(c: c, t: time, v: v, h: h, l: l))
                t.add(meters: 60, seconds: 60 / v, speed: v, lean: (max(0, -l), max(0, l)), altitude: h)
            }
            let r = Ride(trip: t, end: time, from: p.0, to: p.1)
            rides.append(r)
            try? JSONEncoder().encode(list).write(to: file(r), options: .atomic)
        }
        index()
    }

    /// Points at equal distances along a line.
    private static func even(_ line: [Coord], step: Double) -> [Coord] {
        guard var at = line.first else { return [] }
        var out = [at], rest = step
        for b in line.dropFirst() {
            var d = Geo.distance(at, b)
            while d >= rest {
                at = Geo.move(at, meters: rest, bearing: Geo.bearing(at, b))
                out.append(at)
                d = Geo.distance(at, b)
                rest = step
            }
            rest -= d
            at = b
        }
        return out
    }

    /// All rides in one compressed file.
    func backup() async -> URL? {
        finish()
        let list = rides.map { ($0, file($0)) }
        return await Task.detached {
            let items = list.compactMap { r, f in (try? JSONDecoder().decode([RidePoint].self, from: Data(contentsOf: f))).map { RideBackup.Item(ride: r, points: $0) } }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("CFDash-\(Date().formatted(.iso8601.year().month().day())).cfdash")
            guard !items.isEmpty, let d = try? RideBackup(items: items).data(), (try? d.write(to: url, options: .atomic)) != nil else { return nil }
            return url
        }.value
    }

    /// Adds the rides of a backup. Nothing on the iPhone is overwritten by older data. Returns the number of new rides.
    func restore(_ d: Data) async throws -> Int {
        finish()
        let b = try await Task.detached { try RideBackup.read(d) }.value
        let new = b.news(rides).filter { $0.ride.id != trip.start }
        for i in new {
            try JSONEncoder().encode(i.points).write(to: file(i.ride), options: .atomic)
            rides.removeAll { $0.id == i.ride.id }
            rides.append(i.ride)
            outlines[i.ride.id] = nil
        }
        rides.sort { $0.trip.start > $1.trip.start }
        index()
        logLine("[RIDES] backup read: \(b.items.count) rides, \(new.count) new")
        return new.count
    }

    private func index() { try? JSONEncoder().encode(rides).write(to: folder.appendingPathComponent("rides.json"), options: .atomic) }
    private func file(_ r: Ride) -> URL { folder.appendingPathComponent("\(Int(r.trip.start.timeIntervalSince1970)).json") }
    private func load(_ r: Ride) -> [RidePoint] { (try? JSONDecoder().decode([RidePoint].self, from: Data(contentsOf: file(r)))) ?? [] }
    func points(_ r: Ride) -> [RidePoint] { load(r) }

    func gpx(_ r: Ride) -> URL? {
        let iso = ISO8601DateFormatter()
        let body = load(r).map { p in
            "<trkpt lat=\"\(p.c.lat)\" lon=\"\(p.c.lon)\">" + (p.h.map { "<ele>\(Int($0))</ele>" } ?? "") + "<time>\(iso.string(from: p.t))</time></trkpt>"
        }.joined(separator: "\n")
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"CFDash\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk><name>CFDash</name><trkseg>\n\(body)\n</trkseg></trk></gpx>"
        let day = r.trip.start.formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ride-\(day).gpx")
        return (try? Data(xml.utf8).write(to: url)) == nil ? nil : url
    }
}
