// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Faint map behind the glowing rides of the passport, in the blue of the passport.
/// It is drawn on black and laid over the ground with "screen", so black stays invisible.
enum PassMap {
    static let credit = "© OpenMapTiles © OpenStreetMap"

    /// `shape` is the rectangle in the picture that the rides fill. Returns nil if the map cannot be loaded completely.
    static func draw(_ lines: [[Coord]], shape: CGRect, size: CGSize) async -> UIImage? {
        guard let fit = TrackFit(lines, in: shape) else { return nil }
        let a = fit.world(.zero), b = fit.world(CGPoint(x: size.width, y: size.height))
        // A tile is 210 to 420 points wide.
        let z = min(TileStore.maxZoom, max(2, Int(log2(fit.k / 300).rounded())))
        let first = TileID.at(a, z: z), last = TileID.at(b, z: z)
        let list = (first.y...last.y).flatMap { y in (first.x...last.x).map { TileID(z: z, x: $0, y: y) } }
        guard list.count <= 40 else { return nil }
        let tiles = await TileStore.shared.tiles(list)
        guard tiles.count == list.count, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { render(tiles, fit, lines, shape, size) }.value
    }

    private static func render(_ tiles: [TilePaths], _ fit: TrackFit, _ lines: [[Coord]], _ shape: CGRect, _ size: CGSize) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 3
        f.opaque = true
        return UIGraphicsImageRenderer(size: size, format: f).image { r in
            let ctx = r.cgContext
            ctx.setFillColor(Palette.c(0x000000))
            ctx.fill(CGRect(origin: .zero, size: size))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            func each(_ pick: (TilePaths) -> CGPath?, _ body: (CGPath) -> Void) {
                for t in tiles {
                    let n = Double(1 << t.id.z), s = fit.k / n / 4096, o = fit.point(World(x: Double(t.id.x) / n, y: Double(t.id.y) / n))
                    var m = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: o.x, ty: o.y)
                    if let p = pick(t), !p.isEmpty, let q = p.copy(using: &m) { body(q) }
                }
            }
            func fill(_ hex: UInt32, _ pick: (TilePaths) -> CGPath?) {
                ctx.setFillColor(Palette.c(hex))
                each(pick) { ctx.addPath($0); ctx.fillPath(using: .evenOdd) }
            }
            func stroke(_ hex: UInt32, _ width: CGFloat, dash: [CGFloat] = [], _ pick: (TilePaths) -> CGPath?) {
                ctx.setStrokeColor(Palette.c(hex))
                ctx.setLineWidth(width)
                ctx.setLineDash(phase: 0, lengths: dash)
                each(pick) { ctx.addPath($0); ctx.strokePath() }
            }

            fill(0x050E1E) { $0.wood }
            fill(0x131D3A) { $0.town }
            fill(0x173A78) { $0.water }
            stroke(0x1B4182, 0.8) { $0.river }
            let z = tiles.first?.id.z ?? 0
            if z >= 12 { stroke(0x1A2646, 0.5) { $0.roads[.minor] } }
            if z >= 10 { stroke(0x233259, 0.6) { $0.roads[.tertiary] } }
            stroke(0x2D3F70, 0.7) { $0.roads[.secondary] }
            stroke(0x3D528C, 0.9) { $0.roads[.primary] }
            stroke(0x3D528C, 1) { $0.roads[.trunk] }
            stroke(0x566DAE, 1.3) { $0.roads[.motorway] }
            stroke(0x5A6AA6, 0.8, dash: [4, 3]) { $0.border }

            // Only a few places, never under a ride, the title or the large number.
            let track = lines.flatMap { $0 }.map(fit.point), free = CGRect(x: 12, y: shape.minY - 12, width: size.width - 24, height: shape.height + 24)
            var used: [CGRect] = [], names: Set<String> = []
            for l in tiles.flatMap(\.labels).sorted(by: { ($0.rank, $0.text) < ($1.rank, $1.text) }) where (l.kind == .city || l.kind == .town) && used.count < 9 {
                let city = l.kind == .city, at = fit.point(l.world)
                guard free.contains(at) else { continue }
                let line = Draw.line(l.text, size: city ? 10 : 8.5, weight: city ? .semibold : .medium, color: Palette.c(city ? 0xA3B4E2 : 0x8595C6)), w = Draw.width(line)
                let r = CGRect(x: at.x - w / 2, y: at.y - 14, width: w, height: 17)
                if !free.contains(r) || used.contains(where: { $0.intersects(r.insetBy(dx: -8, dy: -5)) }) || track.contains(where: r.insetBy(dx: -4, dy: -4).contains) || !names.insert(l.text).inserted { continue }
                used.append(r)
                Draw.halo(ctx, line, x: r.minX, baseline: at.y - 5, Palette.c(0x000000))
                ctx.setFillColor(Palette.c(city ? 0xA3B4E2 : 0x8595C6))
                ctx.fillEllipse(in: CGRect(x: at.x - 1.3, y: at.y - 1.3, width: 2.6, height: 2.6))
            }
        }
    }
}
