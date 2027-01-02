// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreVideo
import UIKit

/// Draws the complete picture for the display (675SR-R: 800 x 384).
/// At the bottom centre (x 300 to 490, from y 335) the bike overlays its side stand warning,
/// so nothing important goes there.
final class DashRenderer {
    private let map = MapRenderer()
    private var mover = Mover()
    private(set) var pageShown = Page.map
    /// Off for the preview on the iPhone, which blends the pages itself.
    var fades = true
    private var started = false
    private var fading: CGImage?
    private var fadeStart = Date.distantPast
    private var cover: (id: String, image: CGImage?)?

    var mapMillis: Double { map.lastMillis }

    func draw(_ ctx: CGContext, width: Int, height: Int, state s: DashState, now: Date = Date()) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // The pages are laid out for 800 x 384. Displays of another shape get the same picture centred, without distortion.
        let kx = CGFloat(width) / 800, ky = CGFloat(height) / 384, k = min(kx, ky), similar = max(kx, ky) / k < 1.06
        ctx.setFillColor(Palette.c(0x000000))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: similar ? 0 : (CGFloat(width) - 800 * k) / 2, y: similar ? CGFloat(height) : (CGFloat(height) + 384 * k) / 2)
        ctx.scaleBy(x: similar ? kx : k, y: -(similar ? ky : k))
        ctx.clip(to: CGRect(x: 0, y: 0, width: 800, height: 384))
        let next = s.tracker.flatMap { $0.offRoute ? nil : $0.next }
        mover.step(s, now: now, near: next?.distance)
        var page = s.page
        // Switch to the map shortly before a turn, with a gap between switching on and off.
        if s.mapDuringTurn, page == .music || page == .ride, let d = next?.distance {
            let lead = max(260, (s.fix?.speed ?? 0) * 12)
            if d < lead || pageShown == .map && d < lead + 60 { page = .map }
        }
        // On a page change, capture the old page once and fade it out over the new one.
        if fades, started, page != pageShown {
            paint(ctx, s, pageShown, next, now)
            // If the last change is still running, continue from the blend that is visible now.
            blend(ctx, now)
            fading = snapshot(ctx, width, height, similar ? kx : k, similar ? ky : k)
            fadeStart = now
        }
        pageShown = page
        started = true
        paint(ctx, s, page, next, now)
        blend(ctx, now)
    }

    /// Lays the old page over the new one, fainter and fainter.
    private func blend(_ ctx: CGContext, _ now: Date) {
        guard let old = fading else { return }
        let f = now.timeIntervalSince(fadeStart) / 0.5
        guard f >= 0, f < 1 else { fading = nil; return }
        // Only the opacity changes: at 15 frames per second any movement of the whole picture would look jerky.
        ctx.setAlpha(1 - CGFloat(f * f * (3 - 2 * f)))
        Draw.image(ctx, old, CGRect(x: 0, y: 0, width: 800, height: 384))
        ctx.setAlpha(1)
    }

    /// The picture without the black bars, so the cross-fade fits on every display.
    private func snapshot(_ ctx: CGContext, _ width: Int, _ height: Int, _ kx: CGFloat, _ ky: CGFloat) -> CGImage? {
        let w = 800 * kx, h = 384 * ky
        return ctx.makeImage()?.cropping(to: CGRect(x: (CGFloat(width) - w) / 2, y: (CGFloat(height) - h) / 2, width: w, height: h).integral)
    }

    /// During a page change the picture needs the full frame rate even at a standstill.
    var isFading: Bool { fading != nil }

    private func paint(_ ctx: CGContext, _ s: DashState, _ page: Page, _ next: Next?, _ now: Date) {
        let p = s.night ? Palette.night : Palette.day
        switch page {
        case .map:
            drawMap(ctx, s, p, CGRect(x: 0, y: 0, width: 800, height: 384), anchorX: s.tracker == nil ? 400 : 455, right: Grid.right, now)
            navigation(ctx, s, p, next, now)
            corner(ctx, s, p, right: Grid.right, now)
            if let t = s.track, t.playing || now.timeIntervalSince(t.at) < 60 { musicCard(ctx, t, p, now) }
        case .split:
            // The map extends under the rounded corners of the music column.
            drawMap(ctx, s, p, CGRect(x: 0, y: 0, width: 544, height: 384), anchorX: s.tracker == nil ? 256 : 340, right: 496, now)
            navigation(ctx, s, p, next, now)
            corner(ctx, s, p, right: 496, now)
            musicColumn(ctx, s, p, now)
        case .music:
            musicPage(ctx, s, p, now)
            strip(ctx, s, p, next, now, title: tr("Music"))
        case .ride:
            ridePage(ctx, s, p, now)
            strip(ctx, s, p, next, now, title: tr("Ride data"))
        }
        // On pages without a map the message sits in the top bar, where it covers nothing.
        if page == .map || page == .split, s.toastUntil > now, !s.toast.isEmpty { toast(ctx, s.toast, p, split: page == .split) }
    }

    // MARK: Map

    private func drawMap(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ rect: CGRect, anchorX: CGFloat, right: CGFloat, _ now: Date) {
        guard let w = mover.world, let fix = s.fix else {
            ctx.setFillColor(p.land)
            ctx.fill(rect)
            Draw.text(ctx, tr("Waiting for GPS"), (right + Grid.left) / 2, 200, size: 30, weight: .heavy, p.soft, align: .center)
            return
        }
        let anchor = s.northUp ? CGPoint(x: anchorX, y: 205) : CGPoint(x: anchorX, y: 278)
        let v = MapView(center: w, lat: fix.coord.lat, heading: s.northUp ? 0 : mover.heading, mpp: mover.mpp, anchor: anchor, rect: rect, night: s.night)
        map.draw(ctx, v)
        ctx.saveGState()
        ctx.clip(to: rect)
        if let t = s.tracker { route(ctx, t, v, p) }
        map.labels(ctx, v, avoid: [CGRect(x: anchor.x - 30, y: anchor.y - 40, width: 60, height: 70),
                                   s.tracker == nil ? .zero : CGRect(x: 0, y: 0, width: 292, height: s.bend == nil ? 180 : 296),
                                   CGRect(x: right - 104, y: 0, width: rect.maxX - right + 104, height: rect.width > 600 ? 290 : 384), CGRect(x: 0, y: 296, width: 300, height: 88),
                                   s.track != nil && rect.width > 600 ? CGRect(x: 488, y: 284, width: 312, height: 100) : .zero])
        rider(ctx, anchor, s.northUp ? mover.heading : 0, p)
        ctx.restoreGState()
        // Required attribution of the map data.
        Draw.text(ctx, "© OpenStreetMap", right, rect.width > 600 && s.track != nil ? 287 : 380, size: 11, weight: .medium, p.soft, align: .right)
    }

    private func route(_ ctx: CGContext, _ t: RouteTracker, _ v: MapView, _ p: Palette) {
        let reach = 620 * v.mpp, shape = t.route.shape
        func path(_ from: Double, _ to: Double) -> CGPath {
            let path = CGMutablePath()
            var i = t.segment
            while i > 0, t.along[i] > from { i -= 1 }
            path.move(to: v.point(Geo.world(t.point(at: from).coord)))
            i += 1
            while i < shape.count, t.along[i] < to {
                if t.along[i] > from { path.addLine(to: v.point(Geo.world(shape[i]))) }
                i += 1
            }
            path.addLine(to: v.point(Geo.world(t.point(at: to).coord)))
            return path
        }
        let total = t.along.last ?? 0
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        func stroke(_ path: CGPath, _ w: CGFloat, _ c: CGColor) {
            ctx.addPath(path); ctx.setLineWidth(w); ctx.setStrokeColor(c); ctx.strokePath()
        }
        let width = CGFloat(min(17, max(9, 9 / v.mpp)))
        if t.done > 5 { stroke(path(max(0, t.done - reach), t.done), width - 2, p.passed) }
        let ahead = path(t.done, min(total, t.done + reach))
        stroke(ahead, width + 5, p.routeEdge)
        stroke(ahead, width, p.route)
        // White arrow on the route at the next turn.
        if let n = t.next, n.distance < reach, n.maneuver.turn != .destination, n.maneuver.turn != .straight {
            let at = t.along[n.maneuver.index]
            let a = max(t.done, at - 26 * v.mpp), b = min(total, at + 30 * v.mpp)
            if b > a + 2 {
                stroke(path(a, b), width * 0.55, Palette.c(0xFFFFFF))
                let end = v.point(Geo.world(t.point(at: b).coord)), before = v.point(Geo.world(t.point(at: b - 4 * v.mpp).coord))
                ctx.saveGState()
                ctx.translateBy(x: end.x, y: end.y)
                ctx.rotate(by: atan2(end.y - before.y, end.x - before.x) + .pi / 2)
                Draw.polygon(ctx, [(0, -13), (12, 4), (-12, 4)], Palette.c(0xFFFFFF))
                ctx.restoreGState()
            }
        }
        if total - t.done < reach {
            let e = v.point(Geo.world(shape[shape.count - 1]))
            ctx.setFillColor(Palette.c(0xFFFFFF)); ctx.fillEllipse(in: CGRect(x: e.x - 13, y: e.y - 13, width: 26, height: 26))
            ctx.setFillColor(Palette.c(0xE5262B)); ctx.fillEllipse(in: CGRect(x: e.x - 8, y: e.y - 8, width: 16, height: 16))
        }
    }

    private func rider(_ ctx: CGContext, _ at: CGPoint, _ heading: Double, _ p: Palette) {
        ctx.saveGState()
        ctx.translateBy(x: at.x, y: at.y)
        ctx.rotate(by: heading * .pi / 180)
        for (q, c) in [(CGFloat(27), Palette.c(0x000000, 0.18)), (24, Palette.c(0xFFFFFF)), (20, Palette.c(0x0A7BFF))] {
            ctx.setFillColor(c)
            ctx.fillEllipse(in: CGRect(x: -q, y: -q, width: 2 * q, height: 2 * q))
        }
        Draw.polygon(ctx, [(0, -14), (11, 10), (0, 5), (-11, 10)], Palette.c(0xFFFFFF))
        ctx.restoreGState()
    }

    // MARK: Navigation

    private typealias Next = (maneuver: Maneuver, distance: Double, then: Maneuver?, thenDistance: Double)

    private func navigation(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ next: Next?, _ now: Date) {
        guard let t = s.tracker else {
            if !s.street.isEmpty {
                let l = Draw.line(s.street, size: 21, weight: .semibold, color: p.ink, max: Grid.card - 36)
                Draw.card(ctx, CGRect(x: Grid.left, y: Grid.bottom - Grid.bar, width: Draw.width(l) + 36, height: Grid.bar), p.panel)
                Draw.text(ctx, l, x: Grid.left + 18, baseline: Grid.bottom - 15)
            }
            return
        }
        if let n = next {
            let m = n.maneuver, d = Format.distance(n.distance)
            let lanes = n.distance < 900 && !m.lanes.isEmpty && m.lanes.count <= 7
            let then = !lanes && n.then != nil && n.thenDistance < 350 && n.distance < 900
            let x = Grid.left + 14, room = Grid.card - 28
            Draw.card(ctx, CGRect(x: Grid.left, y: Grid.top, width: Grid.card, height: lanes || then ? 164 : 122), p.panel)
            Draw.tile(ctx, m, CGRect(x: Grid.left + 10, y: Grid.top + 10, width: 68, height: 68), 16, p)
            Draw.value(ctx, d.value, d.unit, 108, 79, size: d.unit.isEmpty ? 40 : 52, p, unit: 26)
            let name = m.turn == .destination ? (s.destination.isEmpty ? tr("Destination") : s.destination)
                : m.turn == .roundabout && m.street.isEmpty && m.toward.isEmpty ? tr("Exit \(m.exit ?? 1)") : m.toward.isEmpty ? m.street : m.toward
            Draw.text(ctx, name.isEmpty ? tr("Follow the route") : name, x, 123, size: 22, weight: .bold, p.ink, max: room)
            if lanes {
                let step = min(36, room / CGFloat(m.lanes.count)), first = x + (room - step * CGFloat(m.lanes.count)) / 2
                for (i, l) in m.lanes.enumerated() { Draw.lane(ctx, l, first + step * CGFloat(i), 137, p.ink, p.passed) }
            } else if then, let th = n.then {
                Draw.text(ctx, tr("Then"), x, 162, size: 18, p.soft)
                Draw.arrow(ctx, th, CGRect(x: x + 70, y: 138, width: 34, height: 34), p.ink, soft: p.passed)
                Draw.text(ctx, tr("after \(Format.distanceText(max(20, n.thenDistance)))"), x + 114, 162, size: 18, p.soft)
            }
        } else if t.offRoute, s.noNet, let a = t.away, let f = s.fix {
            // No internet: a quiet pointer back to the old route.
            let d = Format.distance(max(20, a.distance))
            Draw.card(ctx, CGRect(x: Grid.left, y: Grid.top, width: Grid.card, height: 122), p.panel)
            back(ctx, CGRect(x: Grid.left + 10, y: Grid.top + 10, width: 68, height: 68), 16, Geo.turn(mover.heading, Geo.bearing(f.coord, a.coord)), p)
            Draw.value(ctx, d.value, d.unit, 108, 79, size: 52, p, unit: 26)
            Draw.text(ctx, tr("No network, back to the route"), Grid.left + 14, 123, size: 22, weight: .bold, p.ink, max: Grid.card - 28)
        } else if t.offRoute {
            Draw.card(ctx, CGRect(x: Grid.left, y: Grid.top, width: Grid.card, height: 76), p.panel)
            Draw.text(ctx, tr("New route"), Grid.left + 18, 49, size: 25, weight: .heavy, p.ink)
            Draw.text(ctx, tr("calculating …"), Grid.left + 18, 76, size: 19, p.soft)
        }
        if let b = s.bend, !t.offRoute {
            let r = CGRect(x: Grid.left, y: 196, width: 216, height: 88), d = Format.distance(max(20, s.bendIn))
            Draw.card(ctx, r, p.panel)
            TrafficSign.bend(ctx, b, CGRect(x: r.minX + 10, y: r.minY + 10, width: 77, height: 68))
            Draw.value(ctx, d.value, d.unit, r.minX + 98, r.minY + 45, size: 34, p, unit: 19, max: 104)
            Draw.text(ctx, Self.word(b), r.minX + 98, r.minY + 70, size: 18, weight: .bold, p.soft, max: 108)
        }
        // Arrival as in the app: time, remainder and the way as a line.
        let r = CGRect(x: Grid.left, y: Grid.bottom - 68, width: Grid.card, height: 68), x = r.minX + 18, end = r.maxX - 18
        Draw.card(ctx, r, p.panel)
        let w = Draw.text(ctx, Self.time.string(from: now.addingTimeInterval(t.secondsLeft)), x, r.minY + 34, size: 28, weight: .heavy, p.ink)
        Draw.text(ctx, "\(Format.duration(t.secondsLeft)) · \(Format.distanceText(max(20, t.remaining)))", end, r.minY + 33, size: 19, weight: .bold, p.soft, align: .right, max: end - x - w - 12)
        Draw.way(ctx, x, end, r.minY + 51, t.done / max(1, t.done + t.remaining), p)
    }

    private static func word(_ b: Bend) -> String { b.grade == .hairpin ? tr("Hairpin") : b.grade == .sharp ? tr("Sharp bend") : tr("Bend") }

    /// Arrow towards the route, turned by the direction seen from the rider.
    private func back(_ ctx: CGContext, _ r: CGRect, _ radius: CGFloat, _ degrees: Double, _ p: Palette) {
        Draw.box(ctx, r, radius, p.accent)
        ctx.saveGState()
        ctx.translateBy(x: r.midX, y: r.midY)
        ctx.rotate(by: degrees * .pi / 180)
        ctx.scaleBy(x: r.width / 68, y: r.height / 68)
        Draw.polygon(ctx, [(0, -24), (18, 18), (0, 9), (-18, 18)], p.onAccent)
        ctx.restoreGState()
    }

    /// Top bar of the pages without a map: navigation on the left, clock and notices on the right.
    private func strip(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ next: Next?, _ now: Date, title: String) {
        clock(ctx, p, right: Grid.right, now)
        var right = Grid.right - Grid.side - Grid.gap
        if s.rainIn != nil || s.frost {
            weather(ctx, s, CGRect(x: right - Grid.side, y: Grid.top, width: Grid.side, height: Grid.bar), p)
            right -= Grid.side + Grid.gap
        }
        if s.warner != .unknown {
            Draw.warner(ctx, CGRect(x: right - Grid.bar, y: Grid.top, width: Grid.bar, height: Grid.bar), p, lost: s.warner == .lost)
            right -= Grid.bar + Grid.gap
        }
        if s.toastUntil > now, !s.toast.isEmpty {
            Draw.card(ctx, CGRect(x: Grid.left, y: Grid.top, width: right - Grid.left, height: Grid.bar), p.pill)
            Draw.text(ctx, s.toast, Grid.left + 20, 46, size: 22, weight: .bold, Palette.c(0xFFFFFF), max: right - Grid.left - 40)
            return
        }
        let bar = CGRect(x: Grid.left, y: Grid.top, width: right - Grid.left, height: Grid.bar)
        if let b = s.bend {
            Draw.card(ctx, bar, p.panel)
            TrafficSign.bend(ctx, b, CGRect(x: Grid.left + 12, y: Grid.top + 5, width: 38, height: 34))
            let w = Draw.text(ctx, Format.distanceText(max(20, s.bendIn)), Grid.left + 62, 47, size: 26, weight: .heavy, p.ink)
            Draw.text(ctx, Self.word(b), Grid.left + 62 + w + Grid.gap, 46, size: 21, p.soft, max: max(20, right - 18 - Grid.left - 62 - w - Grid.gap))
            return
        }
        if s.noNet, let a = s.tracker?.away, let f = s.fix {
            Draw.card(ctx, bar, p.panel)
            back(ctx, CGRect(x: Grid.left + 4, y: Grid.top + 4, width: 36, height: 36), 18, Geo.turn(mover.heading, Geo.bearing(f.coord, a.coord)), p)
            let w = Draw.text(ctx, Format.distanceText(max(20, a.distance)), Grid.left + 50, 47, size: 26, weight: .heavy, p.ink)
            Draw.text(ctx, tr("No network, back to the route"), Grid.left + 50 + w + Grid.gap, 46, size: 21, p.soft, max: max(20, right - 18 - Grid.left - 50 - w - Grid.gap))
            return
        }
        guard let n = next, let t = s.tracker else {
            Draw.text(ctx, title, Grid.left + 2, 49, size: 32, weight: .heavy, p.ink)
            return
        }
        Draw.card(ctx, CGRect(x: Grid.left, y: Grid.top, width: right - Grid.left, height: Grid.bar), p.panel)
        Draw.tile(ctx, n.maneuver, CGRect(x: Grid.left + 4, y: Grid.top + 4, width: 36, height: 36), 18, p)
        let x = Grid.left + 50, w = Draw.text(ctx, Format.distanceText(n.distance), x, 47, size: 26, weight: .heavy, p.ink)
        let eta = Draw.text(ctx, Self.time.string(from: now.addingTimeInterval(t.secondsLeft)), right - 18, 47, size: 23, weight: .heavy, p.ink, align: .right)
        let from = x + w + Grid.gap
        Draw.text(ctx, n.maneuver.street.isEmpty ? n.maneuver.toward : n.maneuver.street, from, 46, size: 21, p.soft, max: max(20, right - 18 - eta - Grid.gap - from))
    }

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "HH:mm"
        return f
    }()

    private func clock(_ ctx: CGContext, _ p: Palette, right: CGFloat, _ now: Date) {
        Draw.card(ctx, CGRect(x: right - Grid.side, y: Grid.top, width: Grid.side, height: Grid.bar), p.panel)
        Draw.text(ctx, Self.time.string(from: now), right - Grid.side / 2, 47, size: 26, weight: .heavy, p.ink, align: .center)
    }

    /// Drop: rain in this many minutes. Snowflake: ice is possible, with the temperature or the time until rain.
    private func weather(_ ctx: CGContext, _ s: DashState, _ r: CGRect, _ p: Palette) {
        Draw.card(ctx, r, p.panel)
        let text = s.rainIn.map { $0 < 3 ? tr("now") : tr("\($0) min") } ?? "\(Int((s.temperature ?? 0).rounded())) °C"
        // Symbol and text are centred together.
        let icon: CGFloat = s.frost ? 20 : 14, l = Draw.line(text, size: 17, weight: .bold, color: p.ink), x = r.midX - (icon + 5 + Draw.width(l)) / 2
        if s.frost {
            Draw.flake(ctx, CGPoint(x: x + 10, y: r.midY), 10, Palette.c(0x3FA2F7))
        } else {
            Draw.drop(ctx, CGRect(x: x, y: r.midY - 11, width: 14, height: 21), Palette.c(0x3FA2F7))
        }
        Draw.text(ctx, l, x: x + icon + 5, baseline: r.midY + 6)
    }

    /// Right column of the map: clock, speed limit, optional GPS speed, then rain and speed camera app.
    private func corner(_ ctx: CGContext, _ s: DashState, _ p: Palette, right: CGFloat, _ now: Date) {
        clock(ctx, p, right: right, now)
        let mid = right - Grid.side / 2
        var y = Grid.top + Grid.bar + Grid.gap
        if s.limit > 0 {
            TrafficSign.limit(ctx, s.limit, CGRect(x: mid - 38, y: y, width: 76, height: 76))
            y += 76 + Grid.gap
        }
        if s.showSpeed {
            Draw.card(ctx, CGRect(x: right - Grid.side, y: y, width: Grid.side, height: 60), p.panel)
            Draw.text(ctx, "\(Units.speed(s.fix?.speed ?? 0))", mid, y + 38, size: 36, weight: .heavy, p.ink, align: .center)
            Draw.text(ctx, Units.speed, mid, y + 54, size: 13, p.soft, align: .center)
            y += 60 + Grid.gap
        }
        if s.rainIn != nil || s.frost { weather(ctx, s, CGRect(x: right - Grid.side, y: y, width: Grid.side, height: Grid.bar), p) }
        var x = right - Grid.side - Grid.gap
        if s.warner != .unknown {
            Draw.warner(ctx, CGRect(x: x - Grid.bar, y: Grid.top, width: Grid.bar, height: Grid.bar), p, lost: s.warner == .lost)
            x -= Grid.bar + Grid.gap
        }
        if s.battery < 0.2, right > 600 { Draw.text(ctx, "iPhone \(Int(s.battery * 100)) %", x, 45, size: 18, Palette.c(0xFF6A3D), align: .right) }
    }

    private func toast(_ ctx: CGContext, _ text: String, _ p: Palette, split: Bool) {
        let l = Draw.line(text, size: 22, weight: .bold, color: Palette.c(0xFFFFFF), max: 360), w = Draw.width(l) + 40
        let mid: CGFloat = split ? 256 : 484, y: CGFloat = split ? 190 : 72
        Draw.card(ctx, CGRect(x: mid - w / 2, y: y, width: w, height: Grid.bar), p.pill)
        Draw.text(ctx, l, x: mid - w / 2 + 20, baseline: y + 30)
    }

    // MARK: Music

    private func art(_ ctx: CGContext, _ t: Track, _ r: CGRect, _ radius: CGFloat) {
        // The cover is scaled once to the size needed, not for every frame.
        let key = "\(t.id)-\(Int(r.width))-\(t.cover != nil)"
        if cover?.id != key {
            var small: CGImage?
            if let c = t.cover, let b = CGContext(data: nil, width: Int(r.width * Draw.detail), height: Int(r.height * Draw.detail), bitsPerComponent: 8, bytesPerRow: 0, space: Draw.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
                b.interpolationQuality = .high
                b.draw(c, in: CGRect(x: 0, y: 0, width: b.width, height: b.height))
                small = b.makeImage()
            }
            cover = (key, small)
        }
        if let i = cover?.image { Draw.image(ctx, i, r, radius: radius) } else {
            Draw.box(ctx, r, radius, Palette.c(0x2A333E))
            Draw.text(ctx, "♪", r.midX, r.midY + r.height * 0.17, size: r.height * 0.5, Palette.c(0x8593A3), align: .center)
        }
    }

    private func part(_ t: Track, _ now: Date) -> Double { t.duration > 0 ? t.position(now) / t.duration : 0 }

    private func musicCard(_ ctx: CGContext, _ t: Track, _ p: Palette, _ now: Date) {
        let r = CGRect(x: 496, y: Grid.bottom - 76, width: Grid.right - 496, height: 76), x = r.minX + 78, w = r.maxX - 18 - x
        Draw.card(ctx, r, p.panel)
        art(ctx, t, CGRect(x: r.minX + 10, y: r.minY + 10, width: 56, height: 56), 14)
        Draw.text(ctx, t.title, x, r.minY + 29, size: 20, weight: .heavy, p.ink, max: t.playing ? w : w - 28)
        Draw.text(ctx, t.artist, x, r.minY + 49, size: 16, weight: .semibold, p.soft, max: w)
        Draw.way(ctx, x, r.maxX - 18, r.minY + 61, part(t, now), p)
        if !t.playing { Draw.symbol(ctx, playing: true, CGRect(x: r.maxX - 34, y: r.minY + 13, width: 18, height: 18), p.soft) }
    }

    /// Background of the pages without a map: a touch of colour at the top, calm towards the bottom.
    private func ground(_ ctx: CGContext, _ p: Palette, _ r: CGRect, _ top: CGColor) {
        ctx.setFillColor(p.ground)
        ctx.fill(r)
        guard let g = CGGradient(colorsSpace: Draw.space, colors: [top, p.ground] as CFArray, locations: [0, 1]) else { return }
        ctx.drawLinearGradient(g, start: CGPoint(x: r.midX, y: 0), end: CGPoint(x: r.midX, y: 300), options: [])
    }

    private func musicColumn(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ now: Date) {
        // Like the pulled-up card in the app: rounded corners towards the map.
        let r = CGRect(x: 512, y: 0, width: 288, height: 384)
        Draw.box(ctx, CGRect(x: r.minX - 3, y: -3, width: 340, height: 390), 31, Palette.c(0x000000, 0.12))
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: CGRect(x: r.minX, y: 0, width: 340, height: 384), cornerWidth: 28, cornerHeight: 28, transform: nil))
        ctx.clip()
        ground(ctx, p, r, p.lavender)
        ctx.restoreGState()
        let x: CGFloat = 528, w = Grid.right - x, mid = x + w / 2
        guard let t = s.track else {
            Draw.text(ctx, tr("No music"), mid, 200, size: 24, weight: .bold, p.soft, align: .center)
            return
        }
        art(ctx, t, CGRect(x: x, y: Grid.top, width: w, height: w), Grid.radius)
        Draw.text(ctx, t.title, x, 302, size: 23, weight: .heavy, p.ink, max: w)
        Draw.text(ctx, t.artist, x, 325, size: 18, weight: .semibold, p.soft, max: w)
        Draw.way(ctx, x, Grid.right, 341, part(t, now), p)
        Draw.text(ctx, Format.clock(t.position(now)), x, 367, size: 16, p.soft)
        Draw.text(ctx, Format.clock(t.duration), Grid.right, 367, size: 16, p.soft, align: .right)
        Draw.symbol(ctx, playing: t.playing, CGRect(x: mid - 8, y: 352, width: 16, height: 16), p.ink)
    }

    private func musicPage(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ now: Date) {
        // At night the cover colour glows in the background, by day it stays bright.
        ground(ctx, p, CGRect(x: 0, y: 0, width: 800, height: 384), s.night ? s.track?.tint ?? p.lavender : p.lavender)
        let r = CGRect(x: Grid.left, y: Grid.content, width: Grid.right - Grid.left, height: Grid.bottom - Grid.content)
        Draw.card(ctx, r, p.panel)
        guard let t = s.track else {
            Draw.text(ctx, tr("No music is playing"), 400, 230, size: 26, weight: .bold, p.soft, align: .center)
            return
        }
        let side = r.height - 28, x = r.minX + 14 + side + 24, end = r.maxX - 24, w = end - x
        art(ctx, t, CGRect(x: r.minX + 14, y: r.minY + 14, width: side, height: side), 14)
        Draw.text(ctx, t.title, x, 124, size: 37, weight: .heavy, p.ink, max: w)
        Draw.text(ctx, t.artist, x, 158, size: 25, weight: .semibold, p.soft, max: w)
        Draw.way(ctx, x, end, 188, part(t, now), p, height: 6)
        Draw.text(ctx, Format.clock(t.position(now)), x, 222, size: 20, weight: .bold, p.soft)
        Draw.text(ctx, Format.clock(t.duration), end, 222, size: 20, weight: .bold, p.soft, align: .right)
        let m = CGPoint(x: x + w / 2, y: 229)
        ctx.setFillColor(p.ink)
        ctx.fillEllipse(in: CGRect(x: m.x - 25, y: m.y - 25, width: 50, height: 50))
        Draw.symbol(ctx, playing: t.playing, CGRect(x: m.x - 10, y: m.y - 10, width: 20, height: 20), s.night ? p.ground : Palette.c(0xFFFFFF))
        if !t.next.isEmpty {
            Draw.box(ctx, CGRect(x: x, y: 270, width: w, height: 60), 18, p.lavender)
            Draw.text(ctx, tr("Then"), x + 18, 293, size: 16, weight: .semibold, p.soft)
            Draw.text(ctx, t.next, x + 18, 318, size: 21, weight: .bold, p.ink, max: w - 36)
        }
    }

    // MARK: Ride data

    private func ridePage(_ ctx: CGContext, _ s: DashState, _ p: Palette, _ now: Date) {
        ground(ctx, p, CGRect(x: 0, y: 0, width: 800, height: 384), p.lavender)
        // Three cards of equal width: speed, lean angle, trip data.
        let width = (Grid.right - Grid.left - 2 * Grid.gap) / 3
        let cards = (0..<3).map { CGRect(x: Grid.left + CGFloat($0) * (width + Grid.gap), y: Grid.content, width: width, height: Grid.bottom - Grid.content) }
        for r in cards { Draw.card(ctx, r, p.panel) }
        let t = s.trip, first = cards[0].midX, down: CGFloat = s.limit > 0 ? 0 : 52
        Draw.text(ctx, "\(Units.speed(s.fix?.speed ?? 0))", first, 186 + down, size: 112, weight: .heavy, p.ink, align: .center)
        Draw.text(ctx, Units.speed, first, 214 + down, size: 20, weight: .semibold, p.soft, align: .center)
        if s.limit > 0 { TrafficSign.limit(ctx, s.limit, CGRect(x: first - 52, y: 238, width: 104, height: 104)) }

        let c = CGPoint(x: cards[1].midX, y: 208), q: CGFloat = 98, warm = Palette.c(0xFF6B2C)
        func arc(_ from: Double, _ to: Double, _ color: CGColor) {
            func angle(_ lean: Double) -> CGFloat { CGFloat(min(55, max(-55, lean)) * 1.6 - 90) * .pi / 180 }
            ctx.setStrokeColor(color)
            ctx.addArc(center: c, radius: q, startAngle: angle(min(from, to)), endAngle: angle(max(from, to)), clockwise: false)
            ctx.strokePath()
        }
        ctx.setLineCap(.round)
        ctx.setLineWidth(16)
        arc(-55, 55, p.line)
        // Faint: the largest lean of the trip. Strong: the current one.
        if t.leanLeft + t.leanRight > 3 { arc(-t.leanLeft, t.leanRight, warm.copy(alpha: 0.35) ?? warm) }
        if abs(s.lean) > 1 { arc(0, s.lean, warm) }
        Draw.text(ctx, "\(Int(abs(s.lean).rounded()))°", c.x + 8, c.y + 2, size: 62, weight: .heavy, p.ink, align: .center)
        Draw.text(ctx, tr("Lean angle"), c.x, c.y + 30, size: 18, weight: .semibold, p.soft, align: .center)
        for (x, v, name) in [(c.x - 78, t.leanLeft, tr("Left")), (c.x + 78, t.leanRight, tr("Right"))] {
            Draw.text(ctx, "\(Int(v.rounded()))°", x + 4, 300, size: 30, weight: .heavy, p.ink, align: .center)
            Draw.text(ctx, name, x, 324, size: 17, weight: .semibold, p.soft, align: .center)
        }
        Draw.bike(ctx, center: CGPoint(x: c.x, y: 294), width: 66, p.accent)

        func split(_ v: String) -> (String, String) {
            let a = v.split(separator: " ")
            return a.count == 2 ? (String(a[0]), String(a[1])) : (v, "")
        }
        let stats: [(String, String)] = [
            ("\(Format.trip(t.meters).value) \(Format.trip(t.meters).unit)", tr("Distance")),
            (Format.duration(t.moving), tr("Riding time")),
            ("\(Units.speed(t.average)) \(Units.speed)", tr("Average")),
            ("\(Units.speed(t.top)) \(Units.speed)", tr("Top speed")),
            (s.fix?.altitude.map { "\(Int($0.rounded())) m" } ?? "–", tr("Altitude")),
            s.temperature.map { ("\(Int($0.rounded())) °C", tr("Outside")) } ?? ("\(Int(t.climb.rounded())) m", tr("Climb")),
        ]
        let r = cards[2], row = r.height / 3
        for (i, v) in stats.enumerated() {
            let x = r.minX + 20 + CGFloat(i % 2) * (r.width / 2 - 4), y = r.minY + CGFloat(i / 2) * row, (n, unit) = split(v.0)
            Draw.value(ctx, n, unit, x, y + 50, size: 28, p, unit: 16, max: r.width / 2 - 34)
            Draw.text(ctx, v.1, x, y + 74, size: 17, weight: .semibold, p.soft)
            if i > 0, i % 2 == 0 { ctx.setFillColor(p.line); ctx.fill(CGRect(x: r.minX + 20, y: y, width: r.width - 40, height: 1)) }
        }
    }
}

/// Frame source for the encoder: 15 frames per second while riding, 5 at a standstill.
final class DashFrameSource: FrameSource {
    static let fps = 15
    private let width: Int, height: Int
    private let sink: (CVPixelBuffer) -> Void
    private let queue = DispatchQueue(label: "cfdash.dash", qos: .userInteractive)
    private let renderer = DashRenderer()
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var page: Page?
    private var ticks = 0, drawn = 0, count = 0, sum = 0.0, worst = 0.0

    init(width: Int, height: Int, sink: @escaping (CVPixelBuffer) -> Void) {
        self.width = width
        self.height = height
        self.sink = sink
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / Double(Self.fps), leeway: .milliseconds(6))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        ticks += 1
        let s = DashHub.shared.current
        if (s.fix?.speed ?? 0) < 0.8, ticks % 3 != 0, !renderer.isFading, s.page == page { return }
        page = s.page
        guard let pool else { return }
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let b = made else { return }
        let began = CACurrentMediaTime()
        CVPixelBufferLockBaseAddress(b, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b), width: width, height: height, bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: Draw.space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            renderer.draw(ctx, width: width, height: height, state: s)
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        let ms = (CACurrentMediaTime() - began) * 1000
        sum += ms; worst = max(worst, ms); drawn += 1; count += 1
        if drawn == 150 || drawn % 900 == 0 {
            logLine(String(format: "[FRAMES] %d drawn, average %.1f ms, at most %.1f ms, map %.0f ms", drawn, sum / Double(count), worst, renderer.mapMillis))
            sum = 0; worst = 0; count = 0
        }
        sink(b)
    }
}
