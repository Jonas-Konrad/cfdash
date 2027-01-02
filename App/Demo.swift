// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

/// Simulated ride for testing without a bike: "-demo YES". With "-shots YES" every page is saved as an image,
/// with "-detail 3" at three times the size for the website.
@MainActor
final class Demo {
    private unowned let model: DashModel
    private let start = Coord(lat: 46.5506, lon: 11.8735)
    private var at = 0.0
    private var timer: Timer?

    init(_ m: DashModel) {
        model = m
        Draw.detail = max(1, CGFloat(UserDefaults.standard.double(forKey: "detail")))
        Task { [self] in await run() }
    }

    private func run() async {
        await model.rides.seed()
        send(start, 0, 90)
        var t = Track(id: "demo", title: "Curves to the Horizon", artist: "The Test Riders", album: "Demo")
        t.playing = true; t.duration = 214; t.position = 47; t.next = "Summit · The Test Riders"
        t.tint = Palette.c(0x5A2A1E)
        t.cover = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { c in
            for i in 0..<10 {
                UIColor(hue: 0.02 + 0.012 * CGFloat(i), saturation: 0.8, brightness: 0.95 - 0.07 * CGFloat(i), alpha: 1).setFill()
                c.cgContext.fillEllipse(in: CGRect(x: -40 + i * 18, y: 20 + i * 26, width: 380 - i * 30, height: 380 - i * 30))
            }
        }.cgImage
        model.spotify.show(t)
        model.navigator.open("https://www.google.com/maps/dir/46.5506,11.8735/46.4770,11.7710/")
        for _ in 0..<80 where DashHub.shared.current.tracker == nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard let r = DashHub.shared.current.tracker else { logLine("[DEMO] !! no route"); return }
        // Start shortly before the third turn so everything is visible.
        let turns = r.route.maneuvers.filter { ![.start, .straight, .destination].contains($0.turn) }
        at = max(0, r.along[turns[min(2, turns.count - 1)].index] - 900)
        let tick = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
        RunLoop.main.add(tick, forMode: .common)
        timer = tick
        if UserDefaults.standard.bool(forKey: "shots") { await shots() }
    }

    private func step() {
        guard let t = DashHub.shared.current.tracker else { return }
        let v = 19 + 3 * sin(at / 200)
        at += v
        let p = t.point(at: at)
        send(p.coord, v, p.heading)
    }

    private func send(_ c: Coord, _ v: Double, _ course: Double) {
        let f = Fix(coord: c, speed: v, course: course, accuracy: 5, altitude: 1830 + 20 * sin(at / 500), time: Date())
        model.update(f)
        if v > 0 { model.record(f) }
    }

    private func shots() async {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? await Task.sleep(for: .seconds(14))
        for (name, page, night, free) in [("warm-up", Page.map, false, false), ("map-day", .map, false, false), ("map-night", .map, true, false), ("split-night", .split, true, false),
                                          ("music-night", .music, true, false), ("ride-night", .ride, true, false), ("free", .map, false, true),
                                          ("split-day", .split, false, false), ("bend-day", .map, false, false), ("bend-ride", .ride, true, false), ("lost", .map, true, false), ("music-day", .music, false, false), ("ride-day", .ride, false, false)] {
            var s = DashHub.shared.current
            s.page = page; s.night = night; s.mapDuringTurn = false; s.showSpeed = page == .map && night
            s.limit = ["map-day": 100, "map-night": 70, "split-night": 120, "ride-night": 60, "ride-day": 70, "split-day": 50][name] ?? 255
            s.warner = name == "map-day" ? .unknown : ["map-night", "free"].contains(name) ? .lost : .alive
            s.temperature = ["split-night": -1, "music-night": 2, "free": 3][name] ?? 9
            if name == "ride-night" { s.lean = -23; s.trip.leanLeft = 34; s.trip.leanRight = 31; s.trip.meters = 48_200; s.trip.moving = 3_720 }
            if name == "ride-day" { s.lean = 17; s.trip.leanLeft = 28; s.trip.leanRight = 36; s.trip.meters = 122_700; s.trip.moving = 8_050 }
            if name == "free" { s.toast = tr("New route"); s.toastUntil = .distantFuture }
            s.rainIn = ["map-night": 25, "split-night": 40, "ride-night": 0][name]
            if free { s.tracker = nil }
            s.bend = name == "bend-day" ? Bend(start: 0, end: 40, angle: -160, radius: 18) : name == "bend-ride" ? Bend(start: 0, end: 40, angle: 70, radius: 40) : nil
            s.bendIn = 120
            if name == "lost", var t = s.tracker, let f = s.fix {
                for i in 1...5 { t.update(Geo.move(f.coord, meters: 300 + Double(i) * 20, bearing: f.course + 60), accuracy: 5, speed: 15, heading: nil) }
                s.tracker = t
                s.noNet = true
            }
            let r = DashRenderer()
            for i in 0..<12 {
                s.fix = DashHub.shared.current.fix
                // Beside the route, so that the arrow back can be checked.
                if name == "lost", let f = s.fix { s.fix?.coord = Geo.move(f.coord, meters: 400, bearing: f.course + 60) }
                let image = Preview.render(r, s)
                if i == 11, let d = image?.jpegData(compressionQuality: Draw.detail > 1 ? 0.95 : 0.82) { try? d.write(to: folder.appendingPathComponent("\(name).jpg")) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        // The page change, halfway through the cross-fade.
        let r = DashRenderer()
        var s = DashHub.shared.current
        s.night = false; s.mapDuringTurn = false; s.limit = 100
        for (i, page) in [Page.map, .map, .map, .map, .map, .ride, .ride].enumerated() {
            s.page = page
            let image = Preview.render(r, s)
            if i == 6, let d = image?.jpegData(compressionQuality: Draw.detail > 1 ? 0.95 : 0.82) { try? d.write(to: folder.appendingPathComponent("fade.jpg")) }
            try? await Task.sleep(for: .milliseconds(180))
        }
        try? Data().write(to: folder.appendingPathComponent("done"))
        logLine("[DEMO] images saved")
    }
}
