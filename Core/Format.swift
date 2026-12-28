// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum Format {
    /// One decimal with the separator of the chosen language.
    static func decimal(_ v: Double) -> String {
        String(format: "%.1f", v).replacingOccurrences(of: ".", with: Locale(identifier: Language.shared.code).decimalSeparator ?? ".")
    }

    /// Distance to the instruction, rounded like a satnav: 850 m, 1.2 km, 14 km or 200 yd, 0.8 mi.
    static func distance(_ m: Double) -> (value: String, unit: String) {
        if m < 20 { return (tr("Now"), "") }
        if Units.miles {
            let y = m / 0.9144
            if y < 300 { return ("\(Int((y / 10).rounded()) * 10)", "yd") }
            if y < 875 { return ("\(Int((y / 50).rounded()) * 50)", "yd") }
        } else {
            if m < 300 { return ("\(Int((m / 10).rounded()) * 10)", "m") }
            if m < 975 { return ("\(Int((m / 50).rounded()) * 50)", "m") }
        }
        let l = Units.long(m)
        return (l < 9.95 ? decimal(l) : "\(Int(l.rounded()))", Units.long)
    }

    /// Length of a trip with one decimal: 48.2 km.
    static func trip(_ m: Double) -> (value: String, unit: String) { (decimal(Units.long(m)), Units.long) }

    static func distanceText(_ m: Double) -> String {
        let d = distance(m)
        return d.unit.isEmpty ? d.value : "\(d.value) \(d.unit)"
    }

    static func duration(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded()))
        return m < 60 ? tr("\(m) min") : "\(m / 60) h \(String(format: "%02d", m % 60))"
    }

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(max(0, s)) / 60, Int(max(0, s)) % 60) }
}

/// Position of the sun for day and night colours (approximation, accurate to a few minutes).
enum Sun {
    static func isUp(_ c: Coord, _ date: Date) -> Bool {
        let r = Double.pi / 180, d = date.timeIntervalSince1970 / 86_400 - 10_957.5
        let g = (357.529 + 0.98560028 * d) * r
        let l = (280.459 + 0.98564736 * d + 1.915 * sin(g) + 0.020 * sin(2 * g)) * r
        let e = 23.439 * r
        let dec = asin(sin(e) * sin(l)), ra = atan2(cos(e) * sin(l), cos(l))
        let sidereal = (280.46061837 + 360.98564736629 * d + c.lon) * r
        return asin(sin(c.lat * r) * sin(dec) + cos(c.lat * r) * cos(dec) * cos(sidereal - ra)) > -0.833 * r
    }
}

/// Data of one trip.
struct Trip: Codable, Equatable {
    var start = Date()
    var meters = 0.0
    var moving = 0.0
    var top = 0.0
    var leanLeft = 0.0
    var leanRight = 0.0
    var climb = 0.0
    private var altitude: Double?

    var average: Double { moving > 0 ? meters / moving : 0 }

    mutating func add(meters d: Double, seconds dt: Double, speed: Double, lean: (left: Double, right: Double), altitude alt: Double?) {
        guard dt > 0, dt < 10, speed >= 0 else { return }
        if speed > 1 { meters += d; moving += dt }
        top = max(top, speed)
        leanLeft = max(leanLeft, lean.left)
        leanRight = max(leanRight, lean.right)
        if let alt {
            let base = altitude ?? alt
            if alt - base > 4 { climb += alt - base; altitude = alt } else if base - alt > 4 || altitude == nil { altitude = alt }
        }
    }
}
