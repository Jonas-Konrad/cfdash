// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation

enum Page: String, CaseIterable, Identifiable, Codable {
    case map, split, music, ride
    var id: String { rawValue }
    var title: String {
        switch self {
        case .map: return tr("Map")
        case .split: return tr("Map and music")
        case .music: return tr("Music")
        case .ride: return tr("Ride data")
        }
    }
    var short: String { self == .split ? tr("Split") : title }
    var icon: String {
        switch self {
        case .map: return "map.fill"
        case .split: return "rectangle.split.2x1.fill"
        case .music: return "music.note"
        case .ride: return "gauge.with.needle.fill"
        }
    }
}

struct Track: Equatable {
    var id = ""
    var title = ""
    var artist = ""
    var album = ""
    var playing = false
    var duration = 0.0
    /// Playback position at the time `at`.
    var position = 0.0
    var at = Date()
    var next = ""
    var cover: CGImage?
    var tint: CGColor?

    func position(_ now: Date) -> Double { min(duration, position + (playing ? now.timeIntervalSince(at) : 0)) }
}

struct Fix {
    var coord: Coord
    var speed: Double
    var course: Double
    var accuracy: Double
    var altitude: Double?
    var time: Date
}

/// Everything the display picture needs. The app writes, the renderer reads a copy.
struct DashState {
    var page = Page.map
    var fix: Fix?
    var tracker: RouteTracker?
    var destination = ""
    /// Off the route without internet.
    var noNet = false
    /// Tight bend shortly ahead, with its distance.
    var bend: Bend?
    var bendIn = 0.0
    var track: Track?
    var limit: UInt8 = 0
    var street = ""
    var trip = Trip()
    var lean = 0.0
    /// Lean angle comes from the gyroscope, otherwise only from the GPS course.
    var leanSensor = false
    var temperature: Double?
    /// From 3 °C the display warns of ice.
    var frost: Bool { (temperature ?? 99) <= 3 }
    /// Minutes until rain, 0 = now.
    var rainIn: Int?
    /// Is the speed camera app running?
    var warner = Heartbeat.Status.unknown
    var night = true
    var showSpeed = false
    /// 0.7 close, 1 normal, 1.5 far.
    var zoom = 1.0
    var mapDuringTurn = true
    var northUp = false
    var toast = ""
    var toastUntil = Date.distantPast
    var battery = 1.0
}

final class DashHub: @unchecked Sendable {
    static let shared = DashHub()
    private let lock = NSLock()
    private var state = DashState()

    var current: DashState { lock.withLock { state } }
    func update(_ change: (inout DashState) -> Void) { lock.withLock { change(&state) } }
    func toast(_ text: String, seconds: Double = 5) {
        update { $0.toast = text; $0.toastUntil = Date().addingTimeInterval(seconds) }
    }
}

/// Smooths the movement between GPS points (one per second) so the map flows.
struct Mover {
    private(set) var world: World?
    private(set) var heading = 0.0
    private(set) var mpp = 1.2
    private var last: Date?

    mutating func step(_ s: DashState, now: Date, near: Double?) {
        guard let fix = s.fix else { return }
        let dt = min(0.5, max(0, last.map { now.timeIntervalSince($0) } ?? 0))
        last = now
        let ahead = fix.speed > 0.8 ? fix.speed * min(2.5, max(0, now.timeIntervalSince(fix.time))) : 0
        var target = fix.coord, course = fix.speed > 1.4 && fix.course >= 0 ? fix.course : heading
        if let t = s.tracker, !t.offRoute, !t.arrived {
            let p = t.point(at: t.done + ahead)
            target = p.coord
            if fix.speed > 1.4 || world == nil { course = p.heading }
        } else if ahead > 0 {
            target = Geo.move(fix.coord, meters: ahead, bearing: course)
        }
        let w = Geo.world(target)
        if let old = world, hypot(w.x - old.x, w.y - old.y) * Geo.metersPerWorld(fix.coord.lat) < 150, dt > 0 {
            let k = 1 - exp(-dt / 0.35)
            world = World(x: old.x + (w.x - old.x) * k, y: old.y + (w.y - old.y) * k)
            heading = Geo.normalize(heading + Geo.turn(heading, course) * (1 - exp(-dt / 0.45)))
        } else {
            world = w
            heading = course
        }
        // Scale follows the speed and zooms in before a turn.
        let kmh = fix.speed * 3.6
        var want = (kmh < 35 ? 0.95 : kmh < 65 ? 1.25 : kmh < 105 ? 1.25 + (kmh - 65) * 0.03 : min(4.2, 2.45 + (kmh - 105) * 0.035)) * s.zoom
        if let near, near < 450 { want = min(want, max(0.75, near / 230)) }
        mpp += (want - mpp) * (last == nil ? 1 : 1 - exp(-dt / 1.3))
    }
}
