// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import CoreText
import UIKit

/// Grid for all pages: same margin, same gap and same row height everywhere.
enum Grid {
    static let left: CGFloat = 16, right: CGFloat = 784, top: CGFloat = 16, bottom: CGFloat = 368
    static let gap: CGFloat = 12, bar: CGFloat = 44, radius: CGFloat = 22
    /// Width of the boxes at the left and right edge.
    static let card: CGFloat = 272, side: CGFloat = 96
    /// Start of the content below the top bar.
    static let content: CGFloat = 76
}

/// Drawing helpers for a context with its origin at the top left.
enum Draw {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func box(_ ctx: CGContext, _ r: CGRect, _ radius: CGFloat, _ color: CGColor) {
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil))
        ctx.fillPath()
    }

    /// Card with a soft edge. The shadow is two faint shapes, a real blur would cost too much battery.
    static func card(_ ctx: CGContext, _ r: CGRect, _ color: CGColor, radius: CGFloat = Grid.radius) {
        box(ctx, r.insetBy(dx: -3, dy: -3).offsetBy(dx: 0, dy: 2), radius + 3, Palette.c(0x000000, 0.05))
        box(ctx, r.insetBy(dx: -1, dy: -1).offsetBy(dx: 0, dy: 1), radius + 1, Palette.c(0x000000, 0.10))
        box(ctx, r, radius, color)
        // Light hairline: lifts the card off the dark map at night, invisible by day.
        ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius - 0.5, cornerHeight: radius - 0.5, transform: nil))
        ctx.setStrokeColor(Palette.c(0xFFFFFF, 0.14))
        ctx.setLineWidth(1)
        ctx.strokePath()
    }

    /// Route or track as a line with a dot at the current position.
    static func way(_ ctx: CGContext, _ x: CGFloat, _ end: CGFloat, _ y: CGFloat, _ part: Double, _ p: Palette, height h: CGFloat = 4) {
        let at = x + h + (end - x - 2 * h) * CGFloat(part.isFinite ? min(1, max(0, part)) : 0)
        box(ctx, CGRect(x: x, y: y - h / 2, width: end - x, height: h), h / 2, p.line)
        box(ctx, CGRect(x: x, y: y - h / 2, width: at - x, height: h), h / 2, p.ink)
        ctx.setFillColor(p.ink)
        ctx.fillEllipse(in: CGRect(x: at - h * 1.4, y: y - h * 1.4, width: h * 2.8, height: h * 2.8))
    }

    /// Number with a small unit behind it. Returns the width.
    @discardableResult
    static func value(_ ctx: CGContext, _ v: String, _ unit: String, _ x: CGFloat, _ baseline: CGFloat, size: CGFloat, _ p: Palette, unit small: CGFloat, max: CGFloat = .infinity) -> CGFloat {
        let full = width(line(v, size: size, weight: .heavy, color: p.ink)) + (unit.isEmpty ? 0 : size * 0.12 + width(line(unit, size: small, weight: .bold, color: p.soft)))
        if full > max { return value(ctx, v, unit, x, baseline, size: size * max / full * 0.99, p, unit: small * max / full * 0.99) }
        let w = text(ctx, v, x, baseline, size: size, weight: .heavy, p.ink)
        return unit.isEmpty ? w : w + size * 0.12 + text(ctx, unit, x + w + size * 0.12, baseline, size: small, weight: .bold, p.soft)
    }

    /// Above 1 only for sharp pictures for the website ("-detail 3"), never on the bike.
    static var detail: CGFloat = 1

    private static var bikes: [String: CGImage] = [:]
    private static let bikeLock = NSLock()
    /// Motorcycle symbol, rendered once per colour at double size.
    static func bike(_ ctx: CGContext, center m: CGPoint, width: CGFloat, _ color: CGColor) {
        let size = CGSize(width: width, height: width * 22.15 / 38.85), key = "\(Int(width))\(color.components ?? [])"
        bikeLock.lock()
        defer { bikeLock.unlock() }
        if bikes[key] == nil, let i = UIImage(named: "Motorcycle")?.withTintColor(UIColor(cgColor: color), renderingMode: .alwaysOriginal) {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 2 * detail
            bikes[key] = UIGraphicsImageRenderer(size: size, format: f).image { _ in i.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
        }
        if let i = bikes[key] { image(ctx, i, CGRect(x: m.x - size.width / 2, y: m.y - size.height / 2, width: size.width, height: size.height)) }
    }

    /// Turn arrow on a coloured tile.
    static func tile(_ ctx: CGContext, _ m: Maneuver, _ r: CGRect, _ radius: CGFloat, _ p: Palette) {
        box(ctx, r, radius, p.accent)
        arrow(ctx, m, r.insetBy(dx: r.width * 0.05, dy: r.height * 0.05), p.onAccent, soft: p.onAccent.copy(alpha: 0.35) ?? p.onAccent)
    }

    static func line(_ s: String, size: CGFloat, weight: UIFont.Weight, color: CGColor, max width: CGFloat? = nil) -> CTLine {
        let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        let make = { (t: String) in
            CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]))
        }
        let full = make(s)
        guard let width, self.width(full) > width else { return full }
        return CTLineCreateTruncatedLine(full, width, .end, make("…")) ?? full
    }

    static func width(_ l: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) }

    static func text(_ ctx: CGContext, _ l: CTLine, x: CGFloat, baseline: CGFloat) {
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(l, ctx)
    }

    enum Align { case left, center, right }

    @discardableResult
    static func text(_ ctx: CGContext, _ s: String, _ x: CGFloat, _ baseline: CGFloat, size: CGFloat, weight: UIFont.Weight = .semibold,
                     _ color: CGColor, align: Align = .left, max: CGFloat? = nil) -> CGFloat {
        let l = line(s, size: size, weight: weight, color: color, max: max), w = width(l)
        text(ctx, l, x: align == .left ? x : align == .center ? x - w / 2 : x - w, baseline: baseline)
        return w
    }

    static func halo(_ ctx: CGContext, _ l: CTLine, x: CGFloat, baseline: CGFloat, _ color: CGColor) {
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(4)
        ctx.setStrokeColor(color)
        for run in CTLineGetGlyphRuns(l) as? [CTRun] ?? [] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &at)
            guard let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { continue }
            for i in 0..<n {
                var t = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x + at[i].x, ty: baseline)
                if let g = CTFontCreatePathForGlyph(font as! CTFont, glyphs[i], &t) { ctx.addPath(g) }
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
        text(ctx, l, x: x, baseline: baseline)
    }

    /// Image the right way up in a context with its origin at the top left.
    static func image(_ ctx: CGContext, _ i: CGImage, _ r: CGRect, radius: CGFloat = 0) {
        ctx.saveGState()
        if radius > 0 {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.clip()
        }
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .medium
        ctx.draw(i, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    static func polygon(_ ctx: CGContext, _ p: [(CGFloat, CGFloat)], _ c: CGColor) {
        ctx.setFillColor(c)
        ctx.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) })
        ctx.closePath()
        ctx.fillPath()
    }

    static func fuel(_ ctx: CGContext, _ r: CGRect) {
        box(ctx, r, 6, Palette.c(0x2B6FE0))
        let x = r.minX, y = r.minY, k = r.width / 26
        box(ctx, CGRect(x: x + 7 * k, y: y + 6 * k, width: 9 * k, height: 14 * k), 1.5, Palette.c(0xFFFFFF))
        box(ctx, CGRect(x: x + 9 * k, y: y + 8 * k, width: 5 * k, height: 4 * k), 0.5, Palette.c(0x2B6FE0))
        ctx.setStrokeColor(Palette.c(0xFFFFFF))
        ctx.setLineWidth(1.6 * k)
        ctx.move(to: CGPoint(x: x + 16 * k, y: y + 13 * k))
        ctx.addLine(to: CGPoint(x: x + 19 * k, y: y + 14 * k))
        ctx.addLine(to: CGPoint(x: x + 19 * k, y: y + 19 * k))
        ctx.strokePath()
    }

    /// Box with a speed camera: the camera app is running. Crossed out: it no longer answers.
    static func warner(_ ctx: CGContext, _ r: CGRect, _ p: Palette, lost: Bool) {
        let body = lost ? p.soft : p.ink, light = lost ? p.soft : p.accent
        card(ctx, r, p.panel)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: r.width / 44, y: r.height / 44)
        box(ctx, CGRect(x: 9, y: 17, width: 19, height: 13), 3, body)
        box(ctx, CGRect(x: 16.5, y: 30, width: 4, height: 7), 1, body)
        ctx.setFillColor(light)
        ctx.fillEllipse(in: CGRect(x: 19, y: 20, width: 7, height: 7))
        ctx.setStrokeColor(light)
        ctx.setLineWidth(2.6)
        ctx.setLineCap(.round)
        for (a, b) in [((31, 17), (35, 12)), ((32.5, 23.5), (37.5, 23.5)), ((31, 30), (35, 35))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] {
            ctx.move(to: CGPoint(x: a.0, y: a.1))
            ctx.addLine(to: CGPoint(x: b.0, y: b.1))
        }
        ctx.strokePath()
        guard lost else { return }
        for (w, c) in [(CGFloat(7), p.panel), (3.2, Palette.c(0xFF453A))] {
            ctx.setLineWidth(w)
            ctx.setStrokeColor(c)
            ctx.move(to: CGPoint(x: 9, y: 37))
            ctx.addLine(to: CGPoint(x: 35, y: 9))
            ctx.strokePath()
        }
    }

    /// Snowflake with six arms.
    static func flake(_ ctx: CGContext, _ m: CGPoint, _ q: CGFloat, _ c: CGColor) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(c)
        ctx.setLineWidth(q * 0.2)
        ctx.setLineCap(.round)
        ctx.translateBy(x: m.x, y: m.y)
        for _ in 0..<6 {
            ctx.move(to: .zero)
            ctx.addLine(to: CGPoint(x: 0, y: -q))
            ctx.move(to: CGPoint(x: -q * 0.32, y: -q * 0.9))
            ctx.addLine(to: CGPoint(x: 0, y: -q * 0.58))
            ctx.addLine(to: CGPoint(x: q * 0.32, y: -q * 0.9))
            ctx.rotate(by: .pi / 3)
        }
        ctx.strokePath()
    }

    /// Raindrop, tip at the top.
    static func drop(_ ctx: CGContext, _ r: CGRect, _ c: CGColor) {
        let q = r.width / 2, m = CGPoint(x: r.midX, y: r.maxY - q)
        ctx.setFillColor(c)
        ctx.move(to: CGPoint(x: r.midX, y: r.minY))
        ctx.addQuadCurve(to: CGPoint(x: m.x + q, y: m.y), control: CGPoint(x: m.x + q * 0.9, y: m.y - q * 0.9))
        ctx.addArc(center: m, radius: q, startAngle: 0, endAngle: .pi, clockwise: false)
        ctx.addQuadCurve(to: CGPoint(x: r.midX, y: r.minY), control: CGPoint(x: m.x - q * 0.9, y: m.y - q * 0.9))
        ctx.fillPath()
    }

    /// Turn arrow drawn into a square.
    static func arrow(_ ctx: CGContext, _ m: Maneuver, _ r: CGRect, _ color: CGColor, soft: CGColor) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: r.width / 100, y: r.height / 100)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(13)
        ctx.setStrokeColor(color)

        func head(_ x: CGFloat, _ y: CGFloat, _ deg: CGFloat) {
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.rotate(by: deg * .pi / 180)
            polygon(ctx, [(0, -25), (22, 4), (-22, 4)], color)
            ctx.restoreGState()
        }
        /// Straight shaft from below, then a branch at the angle `deg` (0 = straight on, positive = right).
        func bend(_ deg: CGFloat, from: CGPoint = CGPoint(x: 50, y: 92), at: CGPoint = CGPoint(x: 50, y: 52), length: CGFloat = 26) {
            let a = deg * .pi / 180, end = CGPoint(x: at.x + sin(a) * length, y: at.y - cos(a) * length)
            ctx.move(to: from)
            ctx.addArc(tangent1End: at, tangent2End: end, radius: abs(deg) > 100 ? 6 : 14)
            ctx.addLine(to: end)
            ctx.strokePath()
            head(end.x, end.y, deg)
        }
        /// Branch that is not taken, faint underneath.
        func ghost(_ deg: CGFloat) {
            let a = deg * .pi / 180
            ctx.setStrokeColor(soft)
            ctx.setLineWidth(11)
            ctx.move(to: CGPoint(x: 50, y: 60))
            ctx.addLine(to: CGPoint(x: 50 + sin(a) * 46, y: 60 - cos(a) * 46))
            ctx.strokePath()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(13)
        }
        let right = CGPoint(x: 36, y: 92), left = CGPoint(x: 64, y: 92)
        switch m.turn {
        case .start, .straight, .ferry: bend(0, at: CGPoint(x: 50, y: 60), length: 28)
        case .slightRight: bend(42)
        case .right: bend(90, from: right, at: CGPoint(x: 36, y: 40), length: 34)
        case .sharpRight: bend(135, from: right, at: CGPoint(x: 36, y: 26), length: 44)
        case .slightLeft: bend(-42)
        case .left: bend(-90, from: left, at: CGPoint(x: 64, y: 40), length: 34)
        case .sharpLeft: bend(-135, from: left, at: CGPoint(x: 64, y: 26), length: 44)
        case .keepRight, .exitRight: ghost(m.turn == .exitRight ? 0 : -28); bend(m.turn == .exitRight ? 48 : 28)
        case .keepLeft, .exitLeft: ghost(m.turn == .exitLeft ? 0 : 28); bend(m.turn == .exitLeft ? -48 : -28)
        case .merge: ghost(-32); bend(0, at: CGPoint(x: 50, y: 60), length: 28)
        case .uturnLeft, .uturnRight:
            let s: CGFloat = m.turn == .uturnLeft ? -1 : 1
            ctx.move(to: CGPoint(x: 50 - 20 * s, y: 92))
            ctx.addLine(to: CGPoint(x: 50 - 20 * s, y: 40))
            ctx.addArc(center: CGPoint(x: 50, y: 40), radius: 20, startAngle: s > 0 ? .pi : 0, endAngle: s > 0 ? 0 : .pi, clockwise: s < 0)
            ctx.addLine(to: CGPoint(x: 50 + 20 * s, y: 60))
            ctx.strokePath()
            head(50 + 20 * s, 62, 180)
        case .roundabout:
            let c = CGPoint(x: 50, y: 48), q: CGFloat = 21
            ctx.setStrokeColor(soft)
            ctx.setLineWidth(11)
            ctx.strokeEllipse(in: CGRect(x: c.x - q, y: c.y - q, width: 2 * q, height: 2 * q))
            ctx.setStrokeColor(color)
            ctx.setLineWidth(13)
            // Mirror the way round the circle where people drive on the left.
            let left = Country.current.leftHand
            // Entry from below. Traffic runs counterclockwise to the exit, clockwise where people drive on the left.
            let out = CGFloat(m.angle) * .pi / 180 - .pi / 2
            ctx.move(to: CGPoint(x: c.x, y: 96))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + q))
            ctx.addArc(center: c, radius: q, startAngle: .pi / 2, endAngle: out, clockwise: !left)
            let end = CGPoint(x: c.x + cos(out) * (q + 12), y: c.y + sin(out) * (q + 12))
            ctx.addLine(to: end)
            ctx.strokePath()
            ctx.saveGState()
            ctx.translateBy(x: end.x, y: end.y)
            ctx.rotate(by: out + .pi / 2)
            polygon(ctx, [(0, -17), (16, 3), (-16, 3)], color)
            ctx.restoreGState()
            // In the small tile the number would not be readable.
            if r.width > 40, let e = m.exit { text(ctx, "\(e)", c.x, c.y + 9, size: 25, weight: .bold, color, align: .center) }
        case .destination:
            ctx.setLineWidth(8)
            ctx.move(to: CGPoint(x: 28, y: 94))
            ctx.addLine(to: CGPoint(x: 28, y: 10))
            ctx.strokePath()
            for y in 0..<4 { for x in 0..<5 {
                ctx.setFillColor((x + y) % 2 == 0 ? color : soft)
                ctx.fill(CGRect(x: 32 + x * 11, y: 10 + y * 11, width: 11, height: 11))
            } }
        }
    }

    /// Small lane arrow, takes a field of 30 by 34 points.
    static func lane(_ ctx: CGContext, _ l: Lane, _ x: CGFloat, _ y: CGFloat, _ on: CGColor, _ off: CGColor) {
        let turns: [(Int, Turn)] = [(2, .straight), (16, .slightLeft), (32, .slightRight), (8, .left), (64, .right), (4, .sharpLeft), (128, .sharpRight), (256, .uturnLeft)]
        for (bit, t) in turns where l.directions & bit != 0 {
            arrow(ctx, Maneuver(turn: t, index: 0, street: "", toward: "", exit: nil, text: "", spoken: "", lanes: [], angle: 0),
                  CGRect(x: x, y: y, width: 30, height: 34), l.use ? on : off, soft: off)
        }
    }

    static func symbol(_ ctx: CGContext, playing: Bool, _ r: CGRect, _ c: CGColor) {
        if playing {
            box(ctx, CGRect(x: r.minX + r.width * 0.18, y: r.minY, width: r.width * 0.24, height: r.height), 2, c)
            box(ctx, CGRect(x: r.minX + r.width * 0.58, y: r.minY, width: r.width * 0.24, height: r.height), 2, c)
        } else {
            polygon(ctx, [(r.minX + r.width * 0.15, r.minY), (r.maxX, r.midY), (r.minX + r.width * 0.15, r.maxY)], c)
        }
    }
}
