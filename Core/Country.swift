// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// What changes on the road from country to country: driving side, units, colour of the speed limit sign and of the
/// road number shields. Everything unknown falls back to the most common European form. Corrections are welcome.
struct Country: Equatable, Sendable {
    /// ISO 3166 code such as "IT", empty = unknown.
    var code: String

    init(_ code: String) { self.code = code.uppercased() }

    var leftHand: Bool { ["GB", "IE", "MT", "CY", "IM", "JE", "GG"].contains(code) }
    var miles: Bool { ["GB", "IM", "JE", "GG"].contains(code) }
    /// Speed limit signs with a yellow instead of a white ground.
    var yellowSigns: Bool { ["SE", "FI", "IS", "AX"].contains(code) }

    /// Warning signs with a yellow ground.
    var yellowWarnings: Bool { yellowSigns || ["PL", "GR", "MK"].contains(code) }

    enum Shield: Sendable { case blue, green, red, yellow, white }
    enum Road: Sendable { case motorway, main, other }

    /// Colour of the shield behind a road number. European route numbers ("E 45") are green everywhere.
    func shield(_ ref: String, _ road: Road) -> Shield {
        if ref.hasPrefix("E"), ref.dropFirst().first.map({ $0 == " " || $0.isNumber }) == true { return .green }
        let all: (Shield, Shield, Shield)
        switch code {
        case "DE": all = (.blue, .yellow, .yellow)
        case "AT": all = (.blue, .blue, .yellow)
        case "CH", "LI": all = (.red, .blue, .white)
        case "IT", "SM", "VA": all = (.green, .blue, .blue)
        case "FR", "MC": all = (.red, .red, .yellow)
        case "ES", "AD": all = (.blue, .red, .yellow)
        case "GB", "IE", "IM", "JE", "GG": all = (.blue, .green, .white)
        case "NL": all = (.red, .yellow, .white)
        case "DK": all = (.green, .yellow, .white)
        case "SE": all = (.blue, .blue, .white)
        case "NO": all = (.green, .green, .white)
        case "FI": all = (.green, .red, .yellow)
        case "PL": all = (.red, .red, .yellow)
        case "CZ", "SK": all = (.red, .blue, .blue)
        case "HU": all = (.blue, .green, .green)
        case "SI", "HR", "RS", "BA", "ME", "BG", "GR": all = (.green, .blue, .blue)
        case "RO": all = (.green, .red, .blue)
        case "EE", "LV", "LT": all = (.red, .red, .yellow)
        default: all = (.blue, .white, .white)
        }
        return road == .motorway ? all.0 : road == .main ? all.1 : all.2
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var here = Country("")
    /// The country the rider is in. Read by the renderer as well, therefore behind a lock.
    static var current: Country {
        get { lock.withLock { here } }
        set { lock.withLock { here = newValue } }
    }
}

/// Kilometres or miles. "auto" follows the country the rider is in.
enum Units: String, CaseIterable, Sendable {
    case auto, metric, imperial

    private static let lock = NSLock()
    nonisolated(unsafe) private static var picked = Units.auto
    static var choice: Units {
        get { lock.withLock { picked } }
        set { lock.withLock { picked = newValue } }
    }
    static var miles: Bool { choice == .imperial || choice == .auto && Country.current.miles }

    static let mile = 1609.344
    static var speed: String { miles ? "mph" : "km/h" }
    static var long: String { miles ? "mi" : "km" }
    static func speed(_ metersPerSecond: Double) -> Int { Int((metersPerSecond * (miles ? 3600 / mile : 3.6)).rounded()) }
    static func long(_ meters: Double) -> Double { meters / (miles ? mile : 1000) }
    /// Number on the speed limit sign. The data is always in km/h, signs in miles come in steps of five.
    static func limit(_ kmh: UInt8) -> Int { miles ? Int((Double(kmh) / mile * 200).rounded()) * 5 : Int(kmh) }
}
