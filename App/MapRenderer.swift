// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreText
import Foundation
import UIKit

/// Map section: rider position, rotation and scale.
struct MapView {
    var center: World
    var lat: Double
    var heading: Double
    /// Metres per pixel.
    var mpp: Double
    /// Pixel at which the rider is placed.
    var anchor: CGPoint
    var rect: CGRect
    var night: Bool

    var pixelsPerWorld: Double { Geo.metersPerWorld(lat) / mpp }

    /// Pixel of a world coordinate.
    func point(_ w: World) -> CGPoint {
        let k = pixelsPerWorld, dx = (w.x - center.x) * k, dy = (w.y - center.y) * k
        let a = -heading * .pi / 180
        return CGPoint(x: anchor.x + dx * cos(a) - dy * sin(a), y: anchor.y + dx * sin(a) + dy * cos(a))
    }

    /// World coordinate at the image centre, which lies ahead of the rider.
    var middle: World {
        let k = pixelsPerWorld, dx = rect.midX - anchor.x, dy = rect.midY - anchor.y, a = heading * .pi / 180
        return World(x: center.x + (dx * cos(a) - dy * sin(a)) / k, y: center.y + (dx * sin(a) + dy * cos(a)) / k)
    }
}

struct Palette {
    var land, wood, grass, town, water, building, rail, casing, minor, tertiary, secondary, primary, motorway: CGColor
    var text, halo, route, routeEdge, passed: CGColor
    /// Cards, text and accent as in the app on the iPhone.
    var panel, ink, soft, accent, onAccent, line, ground, lavender, pill: CGColor

    static func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }

    static let night = Palette(
        land: c(0x171E27), wood: c(0x182C23), grass: c(0x1A2923), town: c(0x212A36), water: c(0x1B4463), building: c(0x2B3644),
        rail: c(0x39424E), casing: c(0x0A0E13), minor: c(0x53637A), tertiary: c(0x6A7C94), secondary: c(0x8698AF), primary: c(0xB59F62),
        motorway: c(0xD0883A), text: c(0xE4EAF1), halo: c(0x0B0F14, 0.9), route: c(0x4C94FF), routeEdge: c(0x0A2350), passed: c(0x51606F),
        panel: c(0x1B1E28, 0.96), ink: c(0xFFFFFF), soft: c(0xB1B7C6), accent: c(0x8FB3FF), onAccent: c(0x0A0F1C), line: c(0x474D60),
        ground: c(0x11131A), lavender: c(0x30365A), pill: c(0x3A416B))

    static let day = Palette(
        land: c(0xF3F1EC), wood: c(0xCFE3C8), grass: c(0xDFECD5), town: c(0xE7E4DE), water: c(0x9CCBEA), building: c(0xD6D1C8),
        rail: c(0xA9A9A9), casing: c(0xB3ACA0), minor: c(0xFFFFFF), tertiary: c(0xFFFFFF), secondary: c(0xFFF3C4), primary: c(0xFFDD8A),
        motorway: c(0xF5A04A), text: c(0x1D2530), halo: c(0xFFFFFF, 0.92), route: c(0x0A7BFF), routeEdge: c(0x0A47A6), passed: c(0x9AA5B1),
        panel: c(0xFFFFFF, 0.97), ink: c(0x0F1A29), soft: c(0x586273), accent: c(0x264DA8), onAccent: c(0xFFFFFF), line: c(0xD3D8E4),
        ground: c(0xF4F6FB), lavender: c(0xDCE3FF), pill: c(0x0F1A29))
}

/// Draws the map with the CPU only, because iOS blocks the GPU while the iPhone is locked.
/// The base image is made a few times per second, slightly larger than the picture, and is
/// only moved and rotated in between. That saves battery and stays smooth.
final class MapRenderer {
    private struct Base {
        var image: CGImage
        var middle: World
        var lat: Double
        var heading: Double
        var mpp: Double
        var night: Bool
        var version: Int
        var labels: [MapLabel]
    }

    private static let side = 1100
    private let store = TileStore.shared
    private let queue = DispatchQueue(label: "cfdash.map", qos: .userInitiated)
    private let lock = NSLock()
    private var base: Base?
    private var busy = false
    private(set) var lastMillis = 0.0

    func draw(_ ctx: CGContext, _ v: MapView) {
        let p = v.night ? Palette.night : Palette.day
        ctx.setFillColor(p.land)
        ctx.fill(v.rect)
        lock.lock()
        let b = base
        if !busy, needs(b, v) {
            busy = true
            queue.async { [self] in
                let made = render(v)
                lock.lock()
                base = made ?? base
                busy = false
                lock.unlock()
            }
        }
        lock.unlock()
        guard let b, b.night == v.night else { return }
        ctx.saveGState()
        ctx.clip(to: v.rect)
        ctx.saveGState()
        let at = v.point(b.middle)
        ctx.translateBy(x: at.x, y: at.y)
        ctx.rotate(by: (b.heading - v.heading) * .pi / 180)
        let k = b.mpp / v.mpp
        ctx.scaleBy(x: k, y: -k)
        ctx.interpolationQuality = .medium
        let s = CGFloat(Self.side)
        ctx.draw(b.image, in: CGRect(x: -s / 2, y: -s / 2, width: s, height: s))
        ctx.restoreGState()
        ctx.restoreGState()
    }

    /// Labels stay horizontal and are therefore drawn onto the finished picture.
    func labels(_ ctx: CGContext, _ v: MapView, avoid: [CGRect]) {
        lock.lock(); let list = base?.labels ?? []; lock.unlock()
        let p = v.night ? Palette.night : Palette.day
        var used = avoid
        for l in list {
            let at = v.point(l.world)
            guard v.rect.insetBy(dx: 12, dy: 12).contains(at) else { continue }
            if l.kind == .fuel {
                let r = CGRect(x: at.x - 13, y: at.y - 13, width: 26, height: 26)
                if used.contains(where: { $0.intersects(r) }) { continue }
                used.append(r)
                Draw.fuel(ctx, r)
                continue
            }
            var shield = false
            if case .shield = l.kind { shield = true }
            let look = shieldColors(l)
            let size: CGFloat = l.kind == .city ? 25 : l.kind == .town ? 22 : shield ? 15 : l.kind == .street ? 16 : 19
            let line = Draw.line(l.text, size: size, weight: shield || l.kind == .city ? .bold : .semibold, color: shield ? look.ink : p.text)
            let w = Draw.width(line)
            let r = CGRect(x: at.x - w / 2 - 5, y: at.y - size * 0.7, width: w + 10, height: size * 1.4)
            if !v.rect.insetBy(dx: 2, dy: 2).contains(r) || used.contains(where: { $0.intersects(r.insetBy(dx: -4, dy: -3)) }) { continue }
            used.append(r)
            if shield {
                Draw.box(ctx, r, 4, look.ground)
                Draw.text(ctx, line, x: at.x - w / 2, baseline: at.y + size * 0.36)
            } else {
                Draw.halo(ctx, line, x: at.x - w / 2, baseline: at.y + size * 0.36, p.halo)
            }
        }
    }

    private func shieldColors(_ l: MapLabel) -> (ground: CGColor, ink: CGColor) {
        guard case .shield(let road) = l.kind else { return (Palette.c(0xFFFFFF), Palette.c(0x111111)) }
        switch Country.current.shield(l.text, road) {
        case .blue: return (Palette.c(0x1C5FB8), Palette.c(0xFFFFFF))
        case .green: return (Palette.c(0x0B7A45), Palette.c(0xFFFFFF))
        case .red: return (Palette.c(0xC4262E), Palette.c(0xFFFFFF))
        case .yellow: return (Palette.c(0xF2C41A), Palette.c(0x111111))
        case .white: return (Palette.c(0xFFFFFF), Palette.c(0x111111))
        }
    }

    private func needs(_ b: Base?, _ v: MapView) -> Bool {
        guard let b, b.night == v.night else { return true }
        if b.version != store.version || abs(Geo.turn(b.heading, v.heading)) > 5 { return true }
        let ratio = b.mpp / v.mpp
        if ratio > 1.12 || ratio < 0.89 { return true }
        let m = v.middle
        return hypot(m.x - b.middle.x, m.y - b.middle.y) * v.pixelsPerWorld > 55
    }

    private func render(_ v: MapView) -> Base? {
        let began = CACurrentMediaTime()
        let version = store.version, side = Self.side, half = Double(side) / 2, k = v.pixelsPerWorld, mid = v.middle
        let pixels = Int(CGFloat(side) * Draw.detail)
        guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: Draw.space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.scaleBy(x: Draw.detail, y: Draw.detail)
        let p = v.night ? Palette.night : Palette.day
        ctx.setFillColor(p.land)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.translateBy(x: half, y: half)
        ctx.scaleBy(x: 1, y: -1)
        ctx.rotate(by: -v.heading * .pi / 180)
        // Choose the tile so that it is about 500 to 1000 pixels wide.
        let z = min(TileStore.maxZoom, max(6, Int(log2(k / 620).rounded())))
        var tiles: [TilePaths] = []
        for t in TileID.around(mid, half: half / k, z: z) {
            // Skip corners outside the visible circle.
            let n = Double(1 << z), dx = (Double(t.x) + 0.5) / n - mid.x, dy = (Double(t.y) + 0.5) / n - mid.y
            if hypot(dx, dy) * k > half + 0.71 * k / n { continue }
            if let found = store.best(t), !tiles.contains(where: { $0 === found }) { tiles.append(found) }
        }
        // Coarse substitute tiles first, fine ones on top.
        tiles.sort { $0.id.z < $1.id.z }

        func each(_ body: (TilePaths, CGFloat) -> Void) {
            for t in tiles {
                let n = Double(1 << t.id.z), s = k / n / 4096
                ctx.saveGState()
                ctx.translateBy(x: (Double(t.id.x) / n - mid.x) * k, y: (Double(t.id.y) / n - mid.y) * k)
                ctx.scaleBy(x: s, y: s)
                if t.id.z < z { ctx.clip(to: CGRect(x: 0, y: 0, width: 4096, height: 4096)) }
                body(t, s)
                ctx.restoreGState()
            }
        }
        func fill(_ c: CGColor, _ path: (TilePaths) -> CGPath?) {
            each { t, _ in if let q = path(t), !q.isEmpty { ctx.setFillColor(c); ctx.addPath(q); ctx.fillPath(using: .evenOdd) } }
        }
        func stroke(_ c: CGColor, _ width: Double, dash: [CGFloat] = [], _ path: (TilePaths) -> CGPath?) {
            each { t, s in
                guard let q = path(t), !q.isEmpty else { return }
                ctx.setStrokeColor(c)
                ctx.setLineWidth(width / s)
                ctx.setLineDash(phase: 0, lengths: dash.map { $0 / s })
                ctx.addPath(q)
                ctx.strokePath()
            }
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        fill(p.grass) { $0.grass }
        fill(p.wood) { $0.wood }
        fill(p.town) { $0.town }
        fill(p.water) { $0.water }
        stroke(p.water, max(1.5, 5 / v.mpp)) { $0.river }
        if v.mpp < 1.8 { fill(p.building) { $0.building } }
        if v.mpp < 6 { stroke(p.rail, 1.6) { $0.rail } }

        // Road width in metres, but never too thin to read.
        func width(_ r: TilePaths.Road) -> Double {
            let (meters, least): (Double, Double)
            switch r {
            case .path: (meters, least) = (1.5, 1)
            case .track: (meters, least) = (2.5, 1.2)
            case .service: (meters, least) = (4, 1.5)
            case .minor: (meters, least) = (7, 2.2)
            case .tertiary: (meters, least) = (9, 3.2)
            case .secondary: (meters, least) = (11, 4)
            case .primary: (meters, least) = (13, 4.8)
            case .trunk: (meters, least) = (15, 5.4)
            case .motorway: (meters, least) = (17, 6)
            }
            return min(22, max(least, meters / v.mpp))
        }
        let shown = TilePaths.Road.allCases.filter { r in
            switch r {
            case .path: return v.mpp < 0.9
            case .track, .service: return v.mpp < 2
            case .minor: return v.mpp < 7
            default: return true
            }
        }
        for r in shown where r.rawValue >= TilePaths.Road.service.rawValue { stroke(p.casing, width(r) + 2.4) { $0.roads[r] } }
        for r in shown {
            let color: CGColor
            switch r {
            case .path, .track: color = v.night ? Palette.c(0x3C4238) : Palette.c(0xB9A98C)
            case .service, .minor: color = p.minor
            case .tertiary: color = p.tertiary
            case .secondary: color = p.secondary
            case .primary, .trunk: color = p.primary
            case .motorway: color = p.motorway
            }
            stroke(color, width(r), dash: r == .path || r == .track ? [5, 5] : []) { $0.roads[r] }
        }
        guard let image = ctx.makeImage() else { return nil }
        lastMillis = (CACurrentMediaTime() - began) * 1000
        return Base(image: image, middle: mid, lat: v.lat, heading: v.heading, mpp: v.mpp, night: v.night, version: version, labels: choose(tiles, v, half / k))
    }

    /// Chooses the labels once per base image so they do not flicker between frames.
    private func choose(_ tiles: [TilePaths], _ v: MapView, _ radius: Double) -> [MapLabel] {
        let mid = v.middle
        var near: [String: [World]] = [:]
        let all = tiles.flatMap(\.labels).filter { l in
            switch l.kind {
            case .street: if v.mpp > 1.3 { return false }
            case .village: if v.mpp > 9 { return false }
            case .fuel: if v.mpp > 4 { return false }
            default: break
            }
            return hypot(l.world.x - mid.x, l.world.y - mid.y) < radius
        }.sorted { ($0.rank, $0.text, $0.world.x) < ($1.rank, $1.text, $1.world.x) }
        return all.filter { l in
            // Repeat equal names only at a distance.
            if near[l.text]?.contains(where: { hypot($0.x - l.world.x, $0.y - l.world.y) * v.pixelsPerWorld < (l.kind == .fuel ? 24 : 300) }) == true { return false }
            near[l.text, default: []].append(l.world)
            return true
        }.prefix(60).map { $0 }
    }
}
