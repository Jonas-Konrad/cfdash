// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Contacts
import MapKit
import SwiftUI

struct Place: Codable, Equatable, Identifiable {
    var name: String
    var detail = ""
    var coord: Coord
    var id: String { "\(coord.lat),\(coord.lon)" }
}

/// Calculates a route from a shared link or a search and guides along it.
@MainActor
final class Navigator: ObservableObject {
    enum Phase: Equatable { case idle, loading(String), active, failed(String) }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var routes: [Route] = []
    @Published private(set) var selected = 0
    @Published private(set) var destination = ""
    @Published private(set) var recent: [Place] = load("recent") ?? []
    @Published private(set) var home: Place? = load("home")
    /// Progress for the user interface, once per GPS point.
    @Published private(set) var live: Live?
    @Published private(set) var heights: [Journey.Height] = []
    @Published private(set) var sky: [Journey.Sky] = []
    @Published private(set) var started = Date()
    @Published private(set) var packing: TileStore.Progress?
    @AppStorage("routeStyle") var style = RouteStyle.fast
    @AppStorage("voice") var voice = false

    struct Live: Equatable {
        var coord: Coord, heading: Double
        var segment: Int, done: Double, remaining: Double, secondsLeft: Double
        var step: Int?, turn: Turn?, street = "", distance = 0.0
        var offRoute: Bool
        var arrival: Date { Date().addingTimeInterval(secondsLeft) }
        var share: Double { done + remaining > 0 ? done / (done + remaining) : 0 }
    }

    /// Asks for a precise position when needed.
    var needFix: (() -> Void)?
    /// After every announcement, because it gives up the audio session.
    var onSpoken: (() -> Void)? { didSet { speaker.onEnd = onSpoken } }
    private var fix: Fix?
    private var tracker: RouteTracker?
    private var stops: [Stop] = []
    private var stopAlong: [Double] = []
    /// Wish from the shared link, on top of the setting.
    private var avoidTolls = false
    private var noTolls: Bool { avoidTolls || UserDefaults.standard.bool(forKey: "avoidTolls") }
    private var job: Task<Void, Never>?
    private var extras: Task<Void, Never>?
    private var outlook: Task<Void, Never>?
    private var lastPlan = Date.distantPast
    private var arrivedAt: Date?
    private var lastLimit: (coord: Coord, time: Date)?
    private var spoken: Set<String> = []
    private let speaker = Speaker()

    // MARK: Accept a destination

    /// Text from the share menu: a link from Google Maps, Apple Maps or Waze, otherwise an address.
    func open(_ text: String) {
        run(tr("Reading route")) { [self] in
            guard let url = MapLink.firstURL(in: text) else {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { throw Problem(tr("The shared text contains no destination.")) }
                return try await plan([Stop(name: t, coord: nil)], tolls: false)
            }
            guard let r = try await resolve(url) else { throw Problem(tr("CFDash cannot read this link.")) }
            logLine("[ROUTE] link read: \(r.stops.count) destination(s), \(r.stops.filter { $0.coord != nil }.count) with coordinates")
            try await plan(r.stops, tolls: r.avoidTolls, style: r.avoidHighways && style == .fast ? .noMotorway : style)
        }
    }

    func go(_ p: Place) {
        run(tr("Calculating route")) { [self] in try await plan([Stop(name: p.name, coord: p.coord)], tolls: avoidTolls) }
    }

    /// Short links lead to the full link through one or more redirects.
    private func resolve(_ start: URL) async throws -> MapLink.Result? {
        var url = start
        for _ in 0..<6 {
            switch MapLink.parse(url) {
            case .route(let r): return r
            case .none: return nil
            case .short(let u):
                let r = try await Net.fetch(URLRequest(url: u), follow: false)
                if let l = r.location, let next = URL(string: l, relativeTo: u)?.absoluteURL { url = next; continue }
                // Some short links answer with a page that contains the full link.
                let page = String(decoding: r.data.prefix(400_000), as: UTF8.self).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "\\u003d", with: "=").replacingOccurrences(of: "\\u0026", with: "&")
                guard let m = page.range(of: #"https://(www\.google\.[a-z.]+/maps|maps\.apple\.com)/[^"'<>\\ ]+"#, options: .regularExpression),
                      let next = URL(string: String(page[m])), next != url else { return nil }
                url = next
            }
        }
        return nil
    }

    // MARK: Calculate

    private struct Problem: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private func run(_ text: String, _ work: @escaping () async throws -> Void) {
        job?.cancel()
        phase = .loading(text)
        DashHub.shared.toast(text + " …", seconds: 20)
        job = Task {
            do {
                try await work()
            } catch {
                guard !Task.isCancelled else { return }
                let why = (error as? Problem)?.errorDescription ?? tr("No route possible. Please check the internet connection.")
                logLine("[ROUTE] !! \(why) (\(error))")
                phase = tracker == nil ? .failed(why) : .active
                DashHub.shared.toast(why, seconds: 8)
            }
        }
    }

    private func position() async throws -> Fix {
        needFix?()
        for _ in 0..<60 {
            if let f = fix, Date().timeIntervalSince(f.time) < 30, f.accuracy < 150 { return f }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard let f = fix else { throw Problem(tr("No GPS position yet.")) }
        return f
    }

    private func plan(_ wanted: [Stop], tolls: Bool, style: RouteStyle? = nil) async throws {
        let from = try await position()
        var list = wanted
        for i in list.indices where list[i].coord == nil {
            guard let hit = try await search(list[i].name, near: from.coord).first else { throw Problem(tr("“\(list[i].name)” was not found.")) }
            list[i].coord = hit.coord
        }
        guard let end = list.last, let target = end.coord else { throw Problem(tr("No destination recognised.")) }
        avoidTolls = tolls
        let found = try await calculate(list, from: from, style: style ?? self.style)
        try Task.checkCancellation()
        stops = list
        started = Date()
        routes = found
        destination = end.name == tr("Point on the map") ? found[0].maneuvers.last?.street ?? end.name : end.name
        if destination.isEmpty { destination = tr("Destination") }
        remember(Place(name: destination, coord: target))
        choose(0)
        DashHub.shared.toast(tr("Route to \(destination)"), seconds: 5)
    }

    private func calculate(_ list: [Stop], from: Fix, style: RouteStyle) async throws -> [Route] {
        lastPlan = Date()
        let heading = from.speed > 3 && from.course >= 0 ? from.course : nil
        let all = [Stop(name: "", coord: from.coord)] + list
        do {
            await Pace.shared.wait()
            let data = try await Net.post(Valhalla.base + "/route", json: Valhalla.routeBody(stops: all, heading: heading, style: style, avoidTolls: noTolls))
            var r = Valhalla.parse(data)
            guard !r.isEmpty else { throw Net.Failure.badReply }
            if style == .curvy { r.sort { $0.curviness > $1.curviness } }
            logLine("[ROUTE] \(r.count) suggestions, \(Int(r[0].length / 1000)) km, \(Int(r[0].duration / 60)) min")
            return r
        } catch {
            try Task.checkCancellation()
            logLine("[ROUTE] routing service not reachable (\(error)), using Apple Maps")
            return [try await AppleRoute.calculate(all.compactMap(\.coord), avoidHighways: style != .fast, avoidTolls: noTolls)]
        }
    }

    func choose(_ i: Int) {
        guard routes.indices.contains(i) else { return }
        selected = i
        begin(routes[i])
    }

    /// Style changed: recalculate the current route.
    func replan() {
        guard !stops.isEmpty else { return }
        let left = remainingStops
        run(tr("Recalculating route")) { [self] in
            let from = try await position()
            let found = try await calculate(left, from: from, style: style)
            try Task.checkCancellation()
            stops = left
            routes = found
            choose(0)
            DashHub.shared.toast(tr("New route"), seconds: 3)
        }
    }

    /// Inserts a stop on the way, such as a fuel station. The other destinations keep their order.
    func addStop(_ p: Place) {
        guard let t = tracker else { return go(p) }
        let at = Journey.place(p.coord, on: t.route.shape, along: t.along, from: t.done, reach: 20_000) ?? t.done
        var left = remainingStops
        let before = zip(stops, stopAlong).filter { $0.1 > t.done + 40 && $0.1 < at }.count
        left.insert(Stop(name: p.name, coord: p.coord), at: min(before, max(0, left.count - 1)))
        run(tr("Adding stop")) { [self] in
            let found = try await calculate(left, from: try await position(), style: style)
            try Task.checkCancellation()
            stops = left
            routes = found
            choose(0)
            DashHub.shared.toast(tr("Stop: \(p.name)"), seconds: 4)
        }
    }

    /// Fuel stations at most 1.2 km from the rest of the route, in the direction of travel.
    func fuelAhead() async -> [(place: Place, ahead: Double)] {
        guard let t = tracker else { return [] }
        let spots = Journey.spots(t.route, along: t.along, count: min(9, max(2, Int(t.remaining / 12_000) + 2))).filter { $0.meters >= t.done - 3000 }
        var out: [(place: Place, ahead: Double)] = []
        for s in spots {
            let r = MKLocalSearch.Request()
            r.naturalLanguageQuery = tr("Fuel station")
            r.resultTypes = .pointOfInterest
            r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
            r.region = MKCoordinateRegion(center: .init(latitude: s.coord.lat, longitude: s.coord.lon), latitudinalMeters: 14_000, longitudinalMeters: 14_000)
            guard !Task.isCancelled else { return [] }
            for i in (try? await MKLocalSearch(request: r).start().mapItems) ?? [] {
                let c = Coord(lat: i.placemark.coordinate.latitude, lon: i.placemark.coordinate.longitude)
                guard !out.contains(where: { Geo.distance($0.place.coord, c) < 60 }),
                      let at = Journey.place(c, on: t.route.shape, along: t.along, from: t.done, reach: 1200) else { continue }
                out.append((Place(name: i.name ?? tr("Fuel station"), detail: i.placemark.locality ?? "", coord: c), at - t.done))
            }
        }
        return out.sorted { $0.ahead < $1.ahead }
    }

    private var remainingStops: [Stop] {
        let done = tracker?.done ?? 0
        let left = zip(stops, stopAlong).filter { $0.1 > done + 40 }.map(\.0)
        return left.isEmpty ? Array(stops.suffix(1)) : left
    }

    private func begin(_ route: Route) {
        var t = RouteTracker(route)
        if let f = fix { t.update(f.coord, accuracy: f.accuracy, speed: f.speed, heading: nil) }
        tracker = t
        arrivedAt = nil
        spoken = []
        var from = 0
        stopAlong = stops.enumerated().map { i, s in
            guard i < stops.count - 1, let c = s.coord else { return t.along.last ?? 0 }
            let near = (from..<route.shape.count).min { Geo.distance(route.shape[$0], c) < Geo.distance(route.shape[$1], c) } ?? from
            from = near
            return t.along[near]
        }
        phase = .active
        publish()
        save()
        outlook?.cancel()
        heights = []
        sky = []
        let along = t.along
        outlook = Task { [weak self] in await self?.look(route, along: along) }
        extras?.cancel()
        extras = Task { [weak self] in
            await self?.loadLimits(route)
            guard !Task.isCancelled else { return }
            await self?.pack(route)
        }
    }

    /// Elevation profile and weather along the route.
    private func look(_ route: Route, along: [Double]) async {
        let fine = Journey.spots(route, along: along, count: 90), coarse = Journey.spots(route, along: along, count: route.length < 15_000 ? 3 : 5)
        if let d = try? await Net.get(Journey.heightURL(fine)), !Task.isCancelled { heights = Journey.heights(d, fine) }
        if let d = try? await Net.get(Journey.skyURL(coarse)), !Task.isCancelled { sky = Journey.sky(d, coarse, start: Date()) }
        if !Task.isCancelled { logLine("[ROUTE] elevation profile: \(heights.count) points, weather on the way: \(sky.count) places") }
    }

    /// Map tiles along the route, so that dead spots do not matter.
    private func pack(_ route: Route) async {
        let result = await TileStore.shared.save(TileStore.corridor(route.shape)) { p in
            if p.done % 20 == 0 { Task { @MainActor [weak self] in self?.packing = p } }
        }
        packing = nil
        logLine("[MAP] route stored: \(result.done) of \(result.total) tiles, \(result.bytes / 1_000_000) MB new, \(result.failed) failed")
    }

    private func loadLimits(_ route: Route) async {
        var limits = [UInt8](repeating: 0, count: route.shape.count)
        var a = 0
        while a < route.shape.count - 1, !Task.isCancelled {
            var b = a + 1, length = 0.0
            while b < route.shape.count - 1, length < 40_000, b - a < 4000 { length += Geo.distance(route.shape[b - 1], route.shape[b]); b += 1 }
            await Pace.shared.wait()
            if let d = try? await Net.post(Valhalla.base + "/trace_attributes", json: Valhalla.limitBody(route.shape[a...b])) {
                Valhalla.applyLimits(d, to: &limits, shape: route.shape, range: a..<(b + 1))
            }
            a = b
            guard !Task.isCancelled, tracker?.route.shape == route.shape else { return }
            tracker?.setLimits(limits)
            publish()
        }
        let known = limits.filter { $0 > 0 }.count
        logLine("[ROUTE] speed limit known for \(known * 100 / max(1, limits.count)) % of the route")
        save()
    }

    func stop() {
        job?.cancel()
        extras?.cancel()
        outlook?.cancel()
        heights = []
        sky = []
        tracker = nil
        routes = []
        stops = []
        packing = nil
        phase = .idle
        publish()
        UserDefaults.standard.removeObject(forKey: "activeRoute")
    }

    // MARK: On the road

    func update(_ f: Fix) {
        fix = f
        guard var t = tracker else {
            freeLimit(f)
            return
        }
        t.update(f.coord, accuracy: f.accuracy, speed: f.speed, heading: f.speed > 3 && f.course >= 0 ? f.course : nil)
        tracker = t
        publish()
        if t.arrived {
            if arrivedAt == nil {
                arrivedAt = Date()
                DashHub.shared.toast(tr("You have arrived"), seconds: 12)
                if voice { speaker.say(tr("You have reached your destination.")) }
            }
            if let a = arrivedAt, Date().timeIntervalSince(a) > 45 { stop() }
            return
        }
        if t.offRoute, Date().timeIntervalSince(lastPlan) > 12, job == nil || !isLoading {
            logLine("[ROUTE] left the route, recalculating")
            replan()
        }
        if voice { announce(t, f) }
    }

    private var isLoading: Bool { if case .loading = phase { return true }; return false }

    private func publish() {
        let t = tracker, name = destination
        live = t.map { t in
            let p = t.point(at: t.done), n = t.next
            return Live(coord: t.offRoute ? fix?.coord ?? p.coord : p.coord, heading: p.heading, segment: t.segment, done: t.done, remaining: t.remaining, secondsLeft: t.secondsLeft,
                        step: n.flatMap { n in t.route.maneuvers.firstIndex { $0 == n.maneuver } }, turn: n?.maneuver.turn,
                        street: n.map { $0.maneuver.street.isEmpty ? $0.maneuver.text : $0.maneuver.street } ?? "", distance: n?.distance ?? 0, offRoute: t.offRoute)
        }
        DashHub.shared.update { s in
            s.tracker = t
            s.destination = name
            if let t { s.limit = t.offRoute ? 0 : t.limit }
        }
    }

    /// Without a route: limit of the current road, one request per 300 m and 12 s at most.
    private func freeLimit(_ f: Fix) {
        guard f.speed > 5, f.course >= 0, f.accuracy < 30 else { return }
        if let l = lastLimit, Geo.distance(l.coord, f.coord) < 300 || Date().timeIntervalSince(l.time) < 12 { return }
        lastLimit = (f.coord, Date())
        Task {
            let body: [String: Any] = ["locations": [["lat": f.coord.lat, "lon": f.coord.lon, "heading": Int(f.course), "radius": 20]], "costing": "motorcycle", "verbose": true]
            await Pace.shared.wait()
            let v = (try? await Net.post(Valhalla.base + "/locate", json: body)).flatMap { Valhalla.parseLocate($0, heading: f.course) } ?? 0
            if tracker == nil { DashHub.shared.update { $0.limit = v } }
        }
    }

    private func announce(_ t: RouteTracker, _ f: Fix) {
        guard let n = t.next, !t.offRoute else { return }
        let far = max(300, f.speed * 22), near = max(45, f.speed * 5)
        let stage = n.distance < near ? "near" : n.distance < far && n.distance > near * 2 ? "far" : ""
        guard !stage.isEmpty, spoken.insert("\(n.maneuver.index)-\(stage)").inserted else { return }
        speaker.say(stage == "near" ? n.maneuver.spoken : Units.miles ? tr("In \(Int((n.distance / 0.9144 / 50).rounded()) * 50) yards: \(n.maneuver.spoken)") : tr("In \(Int((n.distance / 50).rounded()) * 50) metres: \(n.maneuver.spoken)"))
    }

    // MARK: Search and favourites

    func search(_ text: String, near: Coord?) async throws -> [Place] {
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = text
        if let c = near ?? fix?.coord {
            r.region = MKCoordinateRegion(center: .init(latitude: c.lat, longitude: c.lon), latitudinalMeters: 60_000, longitudinalMeters: 60_000)
        }
        let items = try await MKLocalSearch(request: r).start().mapItems
        return items.map {
            let c = $0.placemark.coordinate
            return Place(name: $0.name ?? $0.placemark.title ?? text, detail: $0.placemark.title ?? "", coord: Coord(lat: c.latitude, lon: c.longitude))
        }
    }

    func distance(to p: Place) -> String? { fix.map { Format.distanceText(Geo.distance($0.coord, p.coord)) } }

    func setHome(_ p: Place?) {
        home = p
        Self.store(p, "home")
    }

    private func remember(_ p: Place) {
        recent.removeAll { Geo.distance($0.coord, p.coord) < 80 }
        recent.insert(p, at: 0)
        recent = Array(recent.prefix(12))
        Self.store(recent, "recent")
    }

    func forget(_ at: IndexSet) {
        recent.remove(atOffsets: at)
        Self.store(recent, "recent")
    }

    // MARK: Keep the route across an app restart

    private struct Saved: Codable { var route: Route; var stops: [Stop]; var name: String; var time: Date }

    private func save() {
        guard let t = tracker else { return }
        Self.store(Saved(route: t.route, stops: stops, name: destination, time: Date()), "activeRoute")
    }

    func restore() {
        guard tracker == nil, let s: Saved = Self.load("activeRoute"), Date().timeIntervalSince(s.time) < 8 * 3600 else { return }
        stops = s.stops
        destination = s.name
        started = s.time
        routes = [s.route]
        choose(0)
        logLine("[ROUTE] last route restored")
    }

    private static func store<T: Encodable>(_ v: T?, _ key: String) { UserDefaults.standard.set(v.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

/// The FOSSGIS routing service allows at most one request per second.
actor Pace {
    static let shared = Pace()
    private var next = Date.distantPast
    func wait() async {
        let at = max(Date(), next)
        next = at.addingTimeInterval(1.1)
        try? await Task.sleep(for: .seconds(max(0, at.timeIntervalSinceNow)))
    }
}

/// Fallback if the routing service fails. Apple only supplies text, the direction comes from the geometry.
enum AppleRoute {
    static func calculate(_ points: [Coord], avoidHighways: Bool, avoidTolls: Bool) async throws -> Route {
        var out = Route(shape: [], maneuvers: [], length: 0, duration: 0, name: "")
        for (a, b) in zip(points, points.dropFirst()) {
            let q = MKDirections.Request()
            q.source = item(a)
            q.destination = item(b)
            q.transportType = .automobile
            q.highwayPreference = avoidHighways ? .avoid : .any
            q.tollPreference = avoidTolls ? .avoid : .any
            guard let r = try await MKDirections(request: q).calculate().routes.first else { throw Net.Failure.badReply }
            let last = b == points.last
            for (i, s) in r.steps.enumerated() where s.polyline.pointCount > 0 {
                let part = coords(s.polyline), at = max(0, out.shape.count - 1)
                out.shape += out.shape.isEmpty ? part[...] : part.drop { $0 == out.shape.last }
                let end = i == r.steps.count - 1
                if s.instructions.isEmpty || end && !last { continue }
                out.maneuvers.append(Maneuver(turn: end ? .destination : i == 0 ? .start : .straight, index: end ? out.shape.count - 1 : at, street: street(s.instructions),
                                              toward: "", exit: exit(s.instructions), text: s.instructions, spoken: s.instructions, lanes: [], angle: 0))
            }
            out.length += r.distance
            out.duration += r.expectedTravelTime
            if out.name.isEmpty { out.name = r.name }
        }
        guard out.shape.count > 1 else { throw Net.Failure.badReply }
        for i in out.maneuvers.indices where out.maneuvers[i].turn == .straight {
            let at = out.maneuvers[i].index, s = out.shape
            guard at > 0, at < s.count - 1 else { continue }
            let d = Geo.turn(Geo.bearing(s[max(0, at - 2)], s[at]), Geo.bearing(s[at], s[min(s.count - 1, at + 2)]))
            out.maneuvers[i].angle = d
            out.maneuvers[i].turn = out.maneuvers[i].exit != nil ? .roundabout : abs(d) < 18 ? .straight : abs(d) < 50 ? (d > 0 ? .slightRight : .slightLeft) : abs(d) < 125 ? (d > 0 ? .right : .left) : (d > 0 ? .sharpRight : .sharpLeft)
        }
        return out
    }

    private static func item(_ c: Coord) -> MKMapItem { MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: c.lat, longitude: c.lon))) }

    private static func coords(_ p: MKPolyline) -> [Coord] {
        var list = [CLLocationCoordinate2D](repeating: .init(), count: p.pointCount)
        p.getCoordinates(&list, range: NSRange(location: 0, length: p.pointCount))
        return list.map { Coord(lat: $0.latitude, lon: $0.longitude) }
    }

    private static func street(_ s: String) -> String {
        for w in [" auf die ", " auf den ", " auf ", " in die ", " onto ", " on ", " in "] { if let r = s.range(of: w) { return String(s[r.upperBound...]) } }
        return s
    }

    private static func exit(_ s: String) -> Int? {
        guard s.lowercased().contains("kreisverkehr") || s.lowercased().contains("roundabout") else { return nil }
        return s.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) } ?? 1
    }
}

/// Announcements, for example for a helmet headset. Music gets quieter meanwhile.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()
    var onEnd: (() -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    func say(_ text: String) {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? s.setActive(true)
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: Valhalla.language == "en-US" ? "en-GB" : Valhalla.language)
        synth.speak(u)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in
            guard !self.synth.isSpeaking else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.onEnd?()
        }
    }
}
