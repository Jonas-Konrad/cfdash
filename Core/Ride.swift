// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// `l` is the largest lean since the previous point, positive to the right. Older rides do not have it.
struct RidePoint: Codable, Equatable { var c: Coord; var t: Date; var v: Double; var h: Double?; var l: Double? }

struct Ride: Codable, Identifiable, Equatable {
    var trip: Trip
    var end: Date
    var from: String?
    var to: String?
    var name: String { [from, to].compactMap { $0 }.isEmpty ? tr("Ride") : from == to ? tr("Loop from \(from ?? "")") : "\(from ?? "?") → \(to ?? "?")" }
    var id: Date { trip.start }
}

/// All rides in one file, to keep them safe or move them to another iPhone.
struct RideBackup: Codable {
    struct Item: Codable { var ride: Ride; var points: [RidePoint] }
    enum Problem: Error { case notABackup }

    var format = "cfdash-rides"
    var version = 1
    var made = Date()
    var items: [Item]

    func data() throws -> Data { try (JSONEncoder().encode(self) as NSData).compressed(using: .zlib) as Data }

    static func read(_ d: Data) throws -> RideBackup {
        guard let plain = try? (d as NSData).decompressed(using: .zlib) as Data, let b = try? JSONDecoder().decode(RideBackup.self, from: plain), b.format == "cfdash-rides" else { throw Problem.notABackup }
        return b
    }

    /// Rides that are missing here, or that the backup knows further than the iPhone.
    func news(_ here: [Ride]) -> [Item] {
        var seen = Dictionary(here.map { ($0.id, $0.end) }, uniquingKeysWith: max)
        return items.filter { i in
            guard !i.points.isEmpty, seen[i.ride.id].map({ i.ride.end > $0 }) ?? true else { return false }
            seen[i.ride.id] = i.ride.end
            return true
        }
    }
}

/// End of the app's signature. With a free Apple ID iOS stops opening the app after 7 days.
enum Signature {
    /// The profile is a signed file with a readable property list inside.
    static func expiry(_ profile: Data) -> Date? {
        guard let a = profile.range(of: Data("<key>ExpirationDate</key>".utf8)),
              let b = profile.range(of: Data("<date>".utf8), in: a.upperBound..<profile.endIndex),
              let c = profile.range(of: Data("</date>".utf8), in: b.upperBound..<profile.endIndex) else { return nil }
        return ISO8601DateFormatter().date(from: String(decoding: profile[b.upperBound..<c.lowerBound], as: UTF8.self))
    }

    /// Nil in the simulator and in apps from a store.
    static let end: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(expiry)

    /// The warning starts one day before the end.
    static func warns(_ end: Date?, now: Date = Date()) -> Bool { end.map { $0.timeIntervalSince(now) < 86_400 } ?? false }
}
