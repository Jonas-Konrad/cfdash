// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Rain and temperature on the way: forecast for now and for the places you will reach in 30, 60 and 90 minutes.
@MainActor
final class Weather {
    private var next = Date.distantPast
    private var got = Date.distantPast
    private var stops: [Rain.Stop] = []
    private var slots: [[Rain.Slot]] = []
    private var routeEnd: Coord?

    /// Once per second. Polls every 10 minutes and after a new route.
    func tick(_ wanted: Bool) {
        guard wanted else {
            if !slots.isEmpty { slots = []; publish() }
            next = .distantPast
            return
        }
        let s = DashHub.shared.current
        guard let f = s.fix else { return }
        if s.tracker?.route.shape.last != routeEnd { routeEnd = s.tracker?.route.shape.last; next = .distantPast }
        if Date() >= next {
            next = Date().addingTimeInterval(600)
            var list = [Rain.Stop(coord: f.coord, after: 0)]
            if let t = s.tracker, t.route.duration > 0 {
                let pace = t.route.length / t.route.duration
                for m in [30.0, 60, 90] where t.done + pace * m * 60 < (t.along.last ?? 0) + pace * 1200 {
                    list.append(Rain.Stop(coord: t.point(at: t.done + pace * m * 60).coord, after: m * 60))
                }
            }
            Task { await load(list) }
        }
        publish()
    }

    private func load(_ list: [Rain.Stop]) async {
        guard let d = try? await Net.get(Rain.url(list)) else { next = Date().addingTimeInterval(120); return }
        let r = Rain.parse(d)
        guard r.count == list.count, r.allSatisfy({ !$0.isEmpty }) else { return logLine("[WEATHER] !! answer not readable") }
        let first = slots.isEmpty
        stops = list
        slots = r
        got = Date()
        if first { logLine("[WEATHER] forecast loaded for \(r.count) place(s)") }
        publish()
    }

    private func publish() {
        let now = Date().timeIntervalSince1970, fresh = !slots.isEmpty && Date().timeIntervalSince(got) < 1800
        let rain = fresh ? Rain.minutes(stops, slots, now: now) : nil
        let temp = fresh ? slots[0].first { $0.time > now }?.temp : nil
        DashHub.shared.update { $0.rainIn = rain; $0.temperature = temp }
    }
}
