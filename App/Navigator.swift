// SPDX-License-Identifier: AGPL-3.0-or-later
import AVFoundation
import Contacts
import MapKit
import SwiftUI

struct Place: Codable, Hashable, Identifiable {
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
    /// Off the route and no new one can be fetched. The display then points back to the old route.
    @Published private(set) var noNet = false
    /// The way is fixed by a GPX file or an own ride, so the route type does not matter.
    @Published private(set) var onTour = false
    /// Comparison of all route types before the ride.
    @Published private(set) var plans: [Plan] = []
    @Published private(set) var wish: Wish?
    @Published var picked = RouteStyle.fast
    @Published private(set) var comparing = false
    @Published private(set) var tours: [Tour] = loadTours()
    @AppStorage("routeStyle") var style = RouteStyle.fast
    @AppStorage("voice") var voice = false

    struct Live: Equatable {
        var coord: Coord, heading: Double
        var segment: Int, done: Double, remaining: Double, secondsLeft: Double
        var step: Int?, turn: Turn?, street = "", distance = 0.0
        var offRoute: Bool, noNet = false
        var arrival: Date { Date().addingTimeInterval(secondsLeft) }
        var share: Double { done + remaining > 0 ? done / (done + remaining) : 0 }
    }

    /// What the route types are compared for.
    enum Wish: Equatable {
        case place(Place)
        /// Length in metres, direction in degrees or nil for the best one.
        case loop(length: Double, heading: Double?)
    }

    struct Plan: Identifiable, Equatable {
        var style: RouteStyle
        var route: Route?
        /// Share of the way in bends, as soon as it is known.
        var share: Double?
        var failed = false
        var id: RouteStyle { style }
        static func == (a: Plan, b: Plan) -> Bool { a.style == b.style && a.share == b.share && a.failed == b.failed && a.route?.length == b.route?.length }
    }

    /// Asks for a precise position when needed.
    var needFix: (() -> Void)?
    /// After every announcement, because it gives up the audio session.
    var onSpoken: (() -> Void)? { didSet { speaker.onEnd = onSpoken } }
    private var fix: Fix?
    /// The last route came from Apple Maps because the routing service did not answer.
    private var fallback = false
    private var tracker: RouteTracker?
    private var stops: [Stop] = []
    private var stopAlong: [Double] = []
    /// Wish from the shared link, on top of the setting.
    private var avoidTolls = false
    private var noTolls: Bool { avoidTolls || UserDefaults.standard.bool(forKey: "avoidTolls") }
    private var job: Task<Void, Never>?
    private var planJob: Task<Void, Never>?
    private var extras: Task<Void, Never>?
    private var outlook: Task<Void, Never>?
    private var lastPlan = Date.distantPast
    private var arrivedAt: Date?
    private var lastLimit: (coord: Coord, time: Date)?
    private var spoken: Set<String> = []
    private var rerouting = false
    /// The whole tour. The current route is the way to it plus the rest from `joint.from` on, which begins at point `joint.head`.
    private var tour: Route? { didSet { onTour = tour != nil && !styled } }
    /// The tour came from a route type to a destination, so another type can still be chosen. Set it before `tour`.
    private var styled = false
    private var joint = (head: 0, from: 0)
    /// Stop that was added on the way, such as a fuel station, until it is reached.
    private var halt: Place?
    /// Fuel station as the only destination, chosen from the handlebar.
    private var fuelGoal: Place?
    private var bends: [Bend] = []
    private var turns: [Double] = []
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
        let found = try await find(list, from: from, style: style ?? self.style)
        try Task.checkCancellation()
        keep(found, for: list, style: style ?? self.style)
        halt = nil
        stops = list
        started = Date()
        routes = found
        destination = end.name == tr("Point on the map") ? found[0].maneuvers.last?.street ?? end.name : end.name
        if destination.isEmpty { destination = tr("Destination") }
        remember(Place(name: destination, coord: target))
        choose(0)
        DashHub.shared.toast(tr("Route to \(destination)"), seconds: 5)
    }

    /// The most twisty way to a single destination needs a search of its own, everything else is one request.
    private func find(_ list: [Stop], from: Fix, style: RouteStyle) async throws -> [Route] {
        let found = try await calculate(list, from: from, style: style)
        guard style == .curviest, list.count == 1, let goal = list[0].coord, !fallback else { return found }
        return [try await explore(goal, from: from, base: found).route]
    }

    /// The way of the most twisty type is fixed like a tour. Otherwise every recalculation would lead back to an ordinary road.
    private func keep(_ found: [Route], for list: [Stop], style: RouteStyle) {
        styled = style == .curviest && list.count == 1
        tour = styled ? found[0] : nil
        joint = (0, 0)
    }

    private func calculate(_ list: [Stop], from: Fix, style: RouteStyle) async throws -> [Route] {
        lastPlan = Date()
        fallback = false
        let heading = from.speed > 3 && from.course >= 0 ? from.course : nil
        let all = [Stop(name: "", coord: from.coord)] + list
        do {
            await Pace.shared.wait()
            let data = try await Net.post(Valhalla.base + "/route", json: Valhalla.routeBody(stops: all, heading: heading, style: style, avoidTolls: noTolls))
            var r = Valhalla.parse(data)
            guard !r.isEmpty else { throw Net.Failure.badReply }
            if style == .curvy || style == .curviest { r.sort { $0.curviness > $1.curviness } }
            logLine("[ROUTE] \(r.count) suggestions, \(Int(r[0].length / 1000)) km, \(Int(r[0].duration / 60)) min")
            return r
        } catch {
            try Task.checkCancellation()
            logLine("[ROUTE] routing service not reachable (\(error)), using Apple Maps")
            fallback = true
            return [try await AppleRoute.calculate(all.compactMap(\.coord), avoidHighways: style != .fast && style != .eco, avoidTolls: noTolls)]
        }
    }

    func choose(_ i: Int) {
        guard routes.indices.contains(i) else { return }
        selected = i
        begin(routes[i])
    }

    /// Another route type. An active route is recalculated.
    func setStyle(_ s: RouteStyle) {
        guard s != style else { return }
        objectWillChange.send()
        style = s
        guard !stops.isEmpty, !onTour else { return }
        if styled {
            // The stop on the way to a tour becomes an ordinary one.
            if let h = halt { stops.insert(Stop(name: h.name, coord: h.coord), at: 0); stopAlong.insert(.infinity, at: 0) }
            styled = false
            tour = nil
        }
        replan()
    }

    /// Calculates the current route again.
    func replan() {
        guard !stops.isEmpty else { return }
        run(tr("Recalculating route")) { [self] in
            try await again()
            DashHub.shared.toast(tr("New route"), seconds: 3)
        }
    }

    /// From here to the remaining destinations, or back to the tour.
    private func again() async throws {
        let from = try await position()
        if let tour {
            let at = rejoin(tour, near: halt?.coord ?? from.coord)
            return try await join(tour, at: at, from: from)
        }
        let left = remainingStops, found = try await find(left, from: from, style: style)
        try Task.checkCancellation()
        keep(found, for: left, style: style)
        stops = left
        routes = found
        choose(0)
    }

    /// Left the route: look for a new one without covering the map with messages. Without internet the old route stays.
    private func reroute() {
        rerouting = true
        lastPlan = Date()
        if !noNet { DashHub.shared.toast(tr("Recalculating route") + " …", seconds: 6) }
        job?.cancel()
        job = Task {
            defer { rerouting = false }
            do {
                try await again()
                noNet = false
                publish()
                DashHub.shared.toast(tr("New route"), seconds: 3)
            } catch {
                guard !Task.isCancelled else { return }
                logLine("[ROUTE] no new route (\(error)), pointing back to the old one")
                DashHub.shared.toast("", seconds: 0)
                lastPlan = Date()
                noNet = true
                publish()
            }
        }
    }

    // MARK: Compare route types

    /// Routes of the comparison for the map.
    var planRoutes: [Route] { plans.compactMap(\.route) }
    var planChoice: Int { plans.filter { $0.route != nil }.firstIndex { $0.style == picked } ?? -1 }
    func pick(_ i: Int) {
        let done = plans.filter { $0.route != nil }
        if done.indices.contains(i) { picked = done[i].style }
    }

    /// Calculates all route types one after the other. The first results appear after a few seconds.
    func compare(_ w: Wish) {
        endCompare()
        wish = w
        plans = RouteStyle.allCases.map { Plan(style: $0) }
        comparing = true
        if case .loop = w { picked = style == .curviest ? .curviest : .curvy } else { picked = style }
        planJob = Task {
            do {
                let from = try await position()
                switch w {
                case .place(let p): try await comparePlace(p.coord, from: from)
                case .loop(let length, let heading): try await compareLoop(from.coord, length: length, heading: heading)
                }
            } catch {
                guard !Task.isCancelled else { return }
                logLine("[PLAN] !! \(error)")
            }
            guard !Task.isCancelled else { return }
            for i in plans.indices where plans[i].route == nil { plans[i].failed = true }
            comparing = false
        }
    }

    func endCompare() {
        planJob?.cancel()
        planJob = nil
        plans = []
        wish = nil
        comparing = false
    }

    /// Sends the chosen route to the display.
    func startPlan() {
        guard let w = wish, let p = plans.first(where: { $0.style == picked }), let r = p.route else { return }
        job?.cancel()
        halt = nil
        fuelGoal = nil
        started = Date()
        switch w {
        case .place(let place):
            objectWillChange.send()
            style = p.style
            stops = [Stop(name: place.name, coord: place.coord)]
            keep([r], for: stops, style: style)
            destination = place.name
            remember(place)
        case .loop:
            stops = [Stop(name: tr("Round trip"), coord: r.shape.last)]
            styled = false
            tour = r
            joint = (0, 0)
            destination = tr("Round trip")
        }
        routes = [r]
        selected = 0
        lastPlan = Date()
        begin(r, measured: r.limits.contains { $0 > 0 })
        DashHub.shared.toast(tr("Route to \(destination)"), seconds: 5)
        endCompare()
    }

    private func show(_ s: RouteStyle, _ r: Route?, share: Double? = nil) {
        guard let i = plans.firstIndex(where: { $0.style == s }) else { return }
        plans[i].route = r
        plans[i].share = share
        plans[i].failed = r == nil
    }

    /// One request without the fallback to Apple Maps.
    private func request(_ way: [Stop], heading: Double?, style: RouteStyle) async -> [Route] {
        await Pace.shared.wait()
        guard !Task.isCancelled else { return [] }
        let body = Valhalla.routeBody(stops: way, heading: heading, style: style, avoidTolls: noTolls)
        return (try? await Net.post(Valhalla.base + "/route", json: body)).map(Valhalla.parse) ?? []
    }

    /// Like `request`, but without detours into dead ends. Also returns the places that were used in the end.
    private func smooth(_ way: [Stop], heading: Double?, style: RouteStyle) async -> (route: Route, way: [Stop])? {
        guard let r = await request(way, heading: heading, style: style).first else { return nil }
        var now = (route: r, way: way)
        // A moved place can lead into another dead end, so look twice.
        for _ in 0..<2 {
            let last = now
            guard let better = await Task.detached(operation: { Curves.straightened(last.way, on: last.route.shape) }).value,
                  let b = await request(better, heading: heading, style: style).first else { break }
            now = (b, better)
        }
        return now
    }

    private struct Rated { var route: Route; var pace: [UInt8]? }

    /// Speed limits and legal speeds along a route. Very long routes are rated by their shape only.
    private func measure(_ route: Route) async -> Rated {
        guard route.length < 400_000 else { return Rated(route: route) }
        let n = route.shape.count
        var out = Rated(route: route), limits = [UInt8](repeating: 0, count: n), pace = limits, a = 0
        while a < n - 1 {
            var b = a + 1, length = 0.0
            while b < n - 1, length < 150_000, b - a < 12_000 { length += Geo.distance(route.shape[b - 1], route.shape[b]); b += 1 }
            await Pace.shared.wait()
            guard !Task.isCancelled, let d = try? await Net.post(Valhalla.base + "/trace_attributes", json: Valhalla.limitBody(route.shape[a...b])) else { return out }
            Valhalla.applyLimits(d, to: &limits, pace: &pace, shape: route.shape, range: a..<(b + 1))
            a = b
        }
        // Mostly unknown means that the match failed.
        guard pace.filter({ $0 > 0 }).count * 2 > n else { return out }
        out.route.limits = limits
        out.pace = pace
        return out
    }

    private static func share(_ r: Rated) async -> Double {
        await Task.detached { Curves.share(r.route.shape, pace: r.pace ?? []) }.value
    }

    /// The best of several routes. The shape decides which ones are worth a closer look with speed limits.
    private func best(_ list: [Route], wanted: Double? = nil, known: [Rated] = []) async throws -> Rated {
        let ranked = await Task.detached { list.map { ($0, Curves.rank($0.shape, length: $0.length, wanted: wanted)) }.sorted { $0.1 > $1.1 } }.value
        var near = known
        for (r, _) in ranked.prefix(3) where !near.contains(where: { $0.route.shape == r.shape }) {
            try Task.checkCancellation()
            near.append(await measure(r))
        }
        try Task.checkCancellation()
        // Only like with like: without the limits of one candidate the shape decides for all.
        let fair = near.allSatisfy { $0.pace != nil }, all = near
        let top = await Task.detached {
            all.indices.map { ($0, Curves.rank(all[$0].route.shape, pace: fair ? all[$0].pace ?? [] : [], length: all[$0].route.length, wanted: wanted)) }.max { $0.1 < $1.1 }?.0
        }.value
        guard let top else { throw Net.Failure.badReply }
        return near[top]
    }

    /// The most twisty way to a destination: tries detours to both sides and keeps the best one, however long it is.
    private func explore(_ goal: Coord, from: Fix, base: [Route], known: [Rated] = []) async throws -> Rated {
        let heading = from.speed > 3 && from.course >= 0 ? from.course : nil
        var pool = base
        for v in Curves.detours(from: from.coord, to: goal) {
            try Task.checkCancellation()
            if let r = await smooth([Stop(name: "", coord: from.coord), Stop(name: "", coord: v, radius: 3000), Stop(name: "", coord: goal)], heading: heading, style: .curviest) { pool.append(r.route) }
        }
        try Task.checkCancellation()
        let r = try await best(pool, known: known)
        logLine("[PLAN] \(pool.count) candidates, chosen \(Int(r.route.length / 1000)) km")
        return r
    }

    private func comparePlace(_ goal: Coord, from: Fix) async throws {
        let heading = from.speed > 3 && from.course >= 0 ? from.course : nil
        let way = [Stop(name: "", coord: from.coord), Stop(name: "", coord: goal)]
        var twisty: [Route] = []
        for s in [RouteStyle.fast, .eco, .noMotorway, .curvy] {
            var r = await request(way, heading: heading, style: s)
            try Task.checkCancellation()
            if s == .curvy { r.sort { $0.curviness > $1.curviness }; twisty = r }
            show(s, r.first)
        }
        let known = try await measureShown()
        guard !twisty.isEmpty else { return show(.curviest, nil) }
        let top = try await explore(goal, from: from, base: twisty, known: known.filter { $0.route.shape == twisty[0].shape })
        let share = await Self.share(top)
        try Task.checkCancellation()
        show(.curviest, top.route, share: share)
    }

    /// Adds the share of bends to all routes found so far. Equal routes are only asked for once.
    private func measureShown() async throws -> [Rated] {
        var known: [Rated] = []
        for p in plans where p.share == nil {
            guard let r = p.route else { continue }
            let hit: Rated
            if let k = known.first(where: { $0.route.shape == r.shape }) { hit = k } else { hit = await measure(r); known.append(hit) }
            let share = await Self.share(hit)
            try Task.checkCancellation()
            show(p.style, hit.route, share: share)
        }
        return known
    }

    private func compareLoop(_ start: Coord, length: Double, heading: Double?) async throws {
        typealias Ring = (route: Route, way: [Stop])
        func ring(_ s: RouteStyle, _ h: Double, _ scale: Double, reversed: Bool = false) async throws -> Ring? {
            let p = Curves.circle(start, length: length, heading: h, scale: scale, reversed: reversed)
            let r = await smooth([Stop(name: "", coord: start)] + p.map { Stop(name: "", coord: $0, radius: 2500) } + [Stop(name: "", coord: start)], heading: nil, style: s)
            try Task.checkCancellation()
            return r
        }
        func off(_ r: Route) -> Double { abs(r.length / length - 1) }
        /// Changes the size until the length fits and keeps the closest try.
        func fitted(_ s: RouteStyle, _ h: Double, _ scale: Double, tries: Int, first: Ring? = nil, reversed: Bool = false) async throws -> (ring: Ring, scale: Double)? {
            var done: [(scale: Double, length: Double)] = [], top: (ring: Ring, scale: Double)?, now = scale
            for i in 0..<tries {
                var found = i == 0 ? first : nil
                if found == nil { found = try await ring(s, h, now, reversed: reversed) }
                guard let r = found else { break }
                done.append((now, r.route.length))
                if off(r.route) < top.map({ off($0.ring.route) }) ?? .infinity { top = (r, now) }
                if off(r.route) < 0.1 { break }
                now = Curves.scale(done, wanted: length)
            }
            return top
        }
        // Without a wish the direction with the best bends wins.
        var picks: [(ring: Ring, heading: Double, rated: Rated)] = []
        func attempt(_ h: Double) async throws {
            guard let r = try await ring(.curvy, h, 1) else { return }
            picks.append((r, h, await measure(r.route)))
            try Task.checkCancellation()
        }
        for h in heading.map({ [$0] }) ?? [0, 90, 180, 270] { try await attempt(h) }
        // Where only one road leads in the wanted direction, a little beside it there may be a real circle.
        if let h = heading, picks.first.map({ Curves.overlap($0.ring.route.shape) > 0.2 }) ?? true { try await attempt(h - 30); try await attempt(h + 30) }
        // In the mountains some directions have no circle of the wanted length, then the next one gets a chance.
        var pick: (ring: Ring, scale: Double, heading: Double)?
        let fair = picks.allSatisfy { $0.rated.pace != nil }
        let order = picks.map { ($0, Curves.rank($0.ring.route.shape, pace: fair ? $0.rated.pace ?? [] : [])) }.sorted { $0.1 > $1.1 }.map(\.0)
        for p in order.prefix(3) {
            guard let f = try await fitted(.curvy, p.heading, 1, tries: 4, first: p.ring) else { continue }
            if off(f.ring.route) < pick.map({ off($0.ring.route) }) ?? .infinity { pick = (f.ring, f.scale, p.heading) }
            if off(f.ring.route) < 0.15 { break }
        }
        guard let base = pick else { throw Net.Failure.badReply }
        let dir = base.heading, curvy = base.ring.route
        show(.curvy, curvy)
        for s in [RouteStyle.noMotorway, .eco, .fast] {
            // The same places first: they are known to make a real circle.
            var r = await smooth(base.ring.way, heading: nil, style: s)?.route
            try Task.checkCancellation()
            if r.map({ off($0) > 0.2 }) ?? true, let f = try await fitted(s, dir, base.scale, tries: 3)?.ring.route, off(f) < r.map(off) ?? .infinity { r = f }
            show(s, r)
        }
        let known = try await measureShown()
        var pool = [curvy]
        for (turn, back) in [(-38.0, false), (38, false), (0, true)] {
            if let r = try await fitted(.curviest, dir + turn, base.scale, tries: 2, reversed: back) { pool.append(r.ring.route) }
        }
        let top = try await best(pool, wanted: length, known: known.filter { $0.route.shape == curvy.shape })
        let share = await Self.share(top)
        try Task.checkCancellation()
        show(.curviest, top.route, share: share)
    }

    // MARK: Tours

    /// Follows a fixed way. It starts at its beginning, or right here if the bike is already on it.
    func follow(_ t: Tour) {
        run(tr("Preparing tour")) { [self] in
            let from = try await position(), whole = await match(t)
            try Task.checkCancellation()
            guard whole.shape.count > 1 else { throw Problem(tr("This file contains no tour.")) }
            let near = whole.nearest(from.coord)
            let at = Geo.distance(from.coord, whole.shape[0]) < 300 || near.distance > 300 ? 0 : min(near.index, whole.shape.count - 2)
            let old = (tour, halt, stops, destination, started), wasStyled = styled
            styled = false
            (tour, halt, stops, destination, started) = (whole, nil, [Stop(name: t.name, coord: whole.shape.last)], t.name, Date())
            do { try await join(whole, at: at, from: from) } catch {
                // Without internet the line itself still guides the way, the arrow leads to its start.
                guard !Task.isCancelled, !(error is CancellationError) else { styled = wasStyled; (tour, halt, stops, destination, started) = old; throw error }
                joint = (0, at)
                routes = [whole.from(at)]
                choose(0)
            }
            DashHub.shared.toast(t.name, seconds: 5)
        }
    }

    private func join(_ whole: Route, at: Int, from: Fix) async throws {
        let rest = whole.from(at), goal = whole.shape[at]
        var head = 0, found = rest
        if halt != nil || Geo.distance(from.coord, goal) > 60 {
            let way = [halt.map { Stop(name: $0.name, coord: $0.coord) }, Stop(name: "", coord: goal)].compactMap { $0 }
            guard let leg = try await calculate(way, from: from, style: .noMotorway).first else { throw Net.Failure.badReply }
            head = leg.shape.count
            found = leg.then(rest)
        }
        try Task.checkCancellation()
        joint = (head, at)
        routes = [found]
        choose(0)
    }

    /// Where to get back on the tour: the first place ahead that is about as close as the closest one.
    /// The end of a round trip lies next to its start and must not win.
    private func rejoin(_ whole: Route, near c: Coord) -> Int {
        let now = tracker.map { $0.segment >= joint.head ? joint.from + $0.segment - joint.head : joint.from } ?? joint.from
        let first = min(max(0, now), whole.shape.count - 2), best = whole.nearest(c, from: first).distance * 1.2 + 200
        var i = first
        while i < whole.shape.count - 2, Geo.distance(whole.shape[i], c) > best { i += 1 }
        let hit = i
        // From there the closest point, then a little further on, so that nobody has to turn around.
        var near = (i, Geo.distance(whole.shape[i], c)), meters = 0.0
        while i < whole.shape.count - 2, meters < 1500 {
            meters += Geo.distance(whole.shape[i], whole.shape[i + 1])
            i += 1
            let d = Geo.distance(whole.shape[i], c)
            if d < near.1 { near = (i, d) }
        }
        i = max(hit, near.0)
        meters = 0
        while i < whole.shape.count - 2, meters < 250 { meters += Geo.distance(whole.shape[i], whole.shape[i + 1]); i += 1 }
        return i
    }

    /// Puts a tour on the roads of the map, which adds the turn instructions.
    private func match(_ t: Tour) async -> Route {
        let gap = t.length / Double(max(1, t.line.count - 1))
        var parts: [[Coord]] = [[]], length = 0.0
        for c in t.line {
            if let l = parts[parts.count - 1].last { length += Geo.distance(l, c) }
            parts[parts.count - 1].append(c)
            // The service takes up to 200 km of a track or 20 single points at once.
            if length > 120_000 && gap < 500 || gap >= 500 && parts[parts.count - 1].count >= 18 { parts.append([c]); length = 0 }
        }
        var out: Route?
        for p in parts where p.count > 1 {
            await Pace.shared.wait()
            let plain = Route(line: p, name: t.name)
            let data = gap < 500 ? try? await Net.post(Valhalla.base + "/trace_route", json: Valhalla.traceBody(p))
                : try? await Net.post(Valhalla.base + "/route", json: Valhalla.routeBody(stops: p.map { Stop(name: "", coord: $0, via: true) }, heading: nil, style: .noMotorway, avoidTolls: false))
            var r = data.flatMap { Valhalla.parse($0).first } ?? plain
            // A match that skips parts of the track is worse than the track itself.
            if gap < 500, abs(r.length - plain.length) > plain.length * 0.15 + 300 || Geo.distance(r.shape[r.shape.count - 1], p[p.count - 1]) > 300 { r = plain }
            logLine("[TOUR] \(p.count) points, \(Int(plain.length / 1000)) km, \(r.maneuvers.count) instructions")
            out = out.map { $0.then(r) } ?? r
        }
        var r = out ?? Route(line: t.line, name: t.name)
        r.name = t.name
        return r
    }

    /// Stores a tour from a file and starts it.
    func add(_ t: Tour) {
        tours.removeAll { $0.name == t.name && $0.line == t.line }
        tours.insert(t, at: 0)
        saveTours()
        follow(t)
    }

    func remove(_ t: Tour) {
        tours.removeAll { $0.id == t.id }
        saveTours()
    }

    /// Shows a problem that did not come from a calculation.
    func complain(_ text: String) {
        if tracker == nil { phase = .failed(text) }
        DashHub.shared.toast(text, seconds: 6)
    }

    private static let tourFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tours.json")
    private static let routeFile = tourFile.deletingLastPathComponent().appendingPathComponent("route.json")
    private static func loadTours() -> [Tour] { (try? JSONDecoder().decode([Tour].self, from: Data(contentsOf: tourFile))) ?? [] }
    private func saveTours() { try? JSONEncoder().encode(tours).write(to: Self.tourFile, options: .atomic) }

    /// Inserts a stop on the way, such as a fuel station. The other destinations keep their order.
    func addStop(_ p: Place) {
        guard let t = tracker else { return go(p) }
        let before = halt
        halt = p
        if tour != nil {
            return run(tr("Adding stop")) { [self] in
                do { try await again() } catch { halt = before; throw error }
                DashHub.shared.toast(tr("Stop: \(p.name)"), seconds: 4)
            }
        }
        let at = Journey.place(p.coord, on: t.route.shape, along: t.along, from: t.done, reach: 20_000) ?? t.done
        var left = remainingStops
        let passed = zip(stops, stopAlong).filter { $0.1 > t.done + 40 && $0.1 < at }.count
        left.insert(Stop(name: p.name, coord: p.coord), at: min(passed, max(0, left.count - 1)))
        run(tr("Adding stop")) { [self] in
            let found: [Route]
            do { found = try await calculate(left, from: try await position(), style: style) } catch { halt = before; throw error }
            try Task.checkCancellation()
            stops = left
            routes = found
            choose(0)
            DashHub.shared.toast(tr("Stop: \(p.name)"), seconds: 4)
        }
    }

    /// Triple press on the handlebar: the next fuel station becomes a stop, a second triple press removes it again.
    func toggleFuel() {
        if let g = fuelGoal, stops.count == 1, stops[0].coord == g.coord, tracker != nil { return stop() }
        if let h = halt, tracker != nil {
            halt = nil
            stops.removeAll { $0.coord == h.coord && $0.name == h.name }
            if stops.isEmpty { stop() } else { replan() }
            return
        }
        DashHub.shared.toast(tr("Looking for a fuel station") + " …", seconds: 20)
        Task {
            var hit: Place?
            if tracker != nil { hit = await fuelAhead(first: true).first?.place } else if let c = fix?.coord {
                let r = MKLocalSearch.Request()
                r.naturalLanguageQuery = tr("Fuel station")
                r.resultTypes = .pointOfInterest
                r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
                r.region = MKCoordinateRegion(center: .init(latitude: c.lat, longitude: c.lon), latitudinalMeters: 20_000, longitudinalMeters: 20_000)
                hit = ((try? await MKLocalSearch(request: r).start().mapItems) ?? []).map { Place($0) }.min { Geo.distance($0.coord, c) < Geo.distance($1.coord, c) }
            }
            fuelGoal = tracker == nil ? hit : nil
            guard let hit else { return DashHub.shared.toast(tr("No fuel station found"), seconds: 5) }
            addStop(hit)
        }
    }

    /// Fuel stations at most 1.2 km from the rest of the route, in the direction of travel. `first` ends the search at the first place with a hit.
    func fuelAhead(first: Bool = false) async -> [(place: Place, ahead: Double)] {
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
                if first, at - t.done < 400 { continue }
                out.append((Place(name: i.name ?? tr("Fuel station"), detail: i.placemark.locality ?? "", coord: c), at - t.done))
            }
            if first, !out.isEmpty { break }
        }
        return out.sorted { $0.ahead < $1.ahead }
    }

    private var remainingStops: [Stop] {
        let done = tracker?.done ?? 0
        let left = zip(stops, stopAlong).filter { $0.1 > done + 40 }.map(\.0)
        return left.isEmpty ? Array(stops.suffix(1)) : left
    }

    /// `measured`: the speed limits are already known from the comparison.
    private func begin(_ route: Route, measured: Bool = false) {
        var t = RouteTracker(route)
        if let f = fix { t.update(f.coord, accuracy: f.accuracy, speed: f.speed, heading: nil) }
        tracker = t
        arrivedAt = nil
        noNet = false
        spoken = []
        bends = []
        turns = route.maneuvers.filter { ![.start, .straight].contains($0.turn) }.map { t.along[$0.index] }
        Task { [weak self] in
            let found = await Task.detached { Bends.find(route.shape) }.value
            guard let self, self.tracker?.route.shape == route.shape else { return }
            self.bends = found
            logLine("[ROUTE] \(found.count) bends, \(found.filter { $0.grade == .hairpin }.count) hairpins")
        }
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
            if !measured { await self?.loadLimits(route) }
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
        styled = false
        tour = nil
        halt = nil
        bends = []
        noNet = false
        packing = nil
        phase = .idle
        publish()
        try? FileManager.default.removeItem(at: Self.routeFile)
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
        if let h = halt, Geo.distance(h.coord, f.coord) < 120 { halt = nil; save() }
        if t.offRoute, !rerouting, !isLoading, Date().timeIntervalSince(lastPlan) > (noNet ? 30 : 12) {
            logLine("[ROUTE] left the route, recalculating")
            reroute()
        } else if !t.offRoute, rerouting || noNet {
            // Back on the old route by ourselves.
            if rerouting { job?.cancel() }
            noNet = false
            publish()
        }
        if voice { announce(t, f) }
    }

    private var isLoading: Bool { if case .loading = phase { return true }; return false }

    private func publish() {
        let t = tracker, name = destination, lost = noNet
        var bend: (bend: Bend, distance: Double)?
        if let t, !t.offRoute, let f = fix, UserDefaults.standard.bool(forKey: "bends") { bend = Bends.ahead(bends, done: t.done, speed: f.speed, turns: turns) }
        live = t.map { t in
            let p = t.point(at: t.done), n = t.next
            return Live(coord: t.offRoute ? fix?.coord ?? p.coord : p.coord, heading: p.heading, segment: t.segment, done: t.done, remaining: t.remaining, secondsLeft: t.secondsLeft,
                        step: n.flatMap { n in t.route.maneuvers.firstIndex { $0 == n.maneuver } }, turn: n?.maneuver.turn,
                        street: n.map { $0.maneuver.street.isEmpty ? $0.maneuver.text : $0.maneuver.street } ?? "", distance: n?.distance ?? 0, offRoute: t.offRoute, noNet: lost)
        }
        DashHub.shared.update { s in
            s.tracker = t
            s.destination = name
            s.noNet = lost
            s.bend = bend?.bend
            s.bendIn = bend?.distance ?? 0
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

    private struct Saved: Codable { var route: Route; var stops: [Stop]; var name: String; var time: Date; var tour: Route?; var head: Int?; var from: Int?; var halt: Place?; var styled: Bool? }

    private func save() {
        guard let t = tracker else { return }
        let s = Saved(route: t.route, stops: stops, name: destination, time: Date(), tour: tour, head: joint.head, from: joint.from, halt: halt, styled: styled)
        try? JSONEncoder().encode(s).write(to: Self.routeFile, options: .atomic)
    }

    func restore() {
        // Until 0.7 the route was in the settings, which are not made for long tours.
        UserDefaults.standard.removeObject(forKey: "activeRoute")
        guard tracker == nil, let s = try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: Self.routeFile)), Date().timeIntervalSince(s.time) < 8 * 3600 else { return }
        stops = s.stops
        destination = s.name
        started = s.time
        styled = s.styled ?? false
        tour = s.tour
        joint = (s.head ?? 0, s.from ?? 0)
        halt = s.halt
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
