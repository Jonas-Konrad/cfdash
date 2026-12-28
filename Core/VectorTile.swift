// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Reads Mapbox vector tiles (MVT 2.1). Damaged tiles yield less content, never a crash.
struct VectorTile {
    enum Value: Equatable {
        case string(String), number(Double), bool(Bool)
        var string: String? { if case .string(let s) = self { return s }; return nil }
        var number: Double? { if case .number(let n) = self { return n }; return nil }
    }

    struct Point: Equatable { var x: Int32, y: Int32 }

    struct Feature {
        var type: Int               // 1 point, 2 line, 3 area
        var props: [String: Value]
        var parts: [[Point]]
    }

    struct Layer {
        var name: String
        var extent: Int
        var features: [Feature]
    }

    var layers: [String: Layer] = [:]

    /// `wanted` limits the layers that are read, which saves time and battery.
    init(_ data: Data, wanted: Set<String>) {
        data.withUnsafeBytes { raw in
            var r = Reader(raw)
            while let (field, wire) = r.key() {
                if field == 3, wire == 2, let sub = r.sub() {
                    if let layer = Self.layer(sub, wanted) { layers[layer.name] = layer }
                } else if !r.skip(wire) { break }
            }
        }
    }

    private static func layer(_ reader: Reader, _ wanted: Set<String>) -> Layer? {
        var r = reader
        var name = "", extent = 4096
        var keys: [String] = [], values: [Value] = [], raw: [Reader] = []
        while let (field, wire) = r.key() {
            switch (field, wire) {
            case (1, 2):
                name = r.string() ?? ""
                if !wanted.contains(name) { return nil }
            case (2, 2): if let s = r.sub() { raw.append(s) }
            case (3, 2): keys.append(r.string() ?? "")
            case (4, 2): if let s = r.sub() { values.append(value(s)) }
            case (5, 0): extent = Int(truncatingIfNeeded: r.varint() ?? 4096)
            default: if !r.skip(wire) { return nil }
            }
        }
        guard wanted.contains(name), extent > 0 else { return nil }
        return Layer(name: name, extent: extent, features: raw.map { feature($0, keys, values) })
    }

    private static func value(_ reader: Reader) -> Value {
        var r = reader
        var out = Value.bool(false)
        while let (field, wire) = r.key() {
            switch (field, wire) {
            case (1, 2): out = .string(r.string() ?? "")
            case (2, 5): out = .number(Double(Float(bitPattern: r.fixed32() ?? 0)))
            case (3, 1): out = .number(Double(bitPattern: r.fixed64() ?? 0))
            case (4, 0), (5, 0): out = .number(Double(Int64(bitPattern: r.varint() ?? 0)))
            case (6, 0): out = .number(Double(zigzag(r.varint() ?? 0)))
            case (7, 0): out = .bool(r.varint() == 1)
            default: if !r.skip(wire) { return out }
            }
        }
        return out
    }

    private static func zigzag(_ v: UInt64) -> Int64 { Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1) }

    private static func feature(_ reader: Reader, _ keys: [String], _ values: [Value]) -> Feature {
        var r = reader
        var f = Feature(type: 0, props: [:], parts: [])
        while let (field, wire) = r.key() {
            switch (field, wire) {
            case (2, 2):
                guard var t = r.sub() else { return f }
                while let k = t.varint(), let v = t.varint() {
                    if k < UInt64(keys.count), v < UInt64(values.count) { f.props[keys[Int(k)]] = values[Int(v)] }
                }
            case (3, 0): f.type = Int(truncatingIfNeeded: r.varint() ?? 0)
            case (4, 2): if let g = r.sub() { f.parts = geometry(g) }
            default: if !r.skip(wire) { return f }
            }
        }
        return f
    }

    private static func geometry(_ reader: Reader) -> [[Point]] {
        var r = reader
        var parts: [[Point]] = [], current: [Point] = []
        var x: Int32 = 0, y: Int32 = 0
        func next(_ r: inout Reader) -> Bool {
            guard let a = r.varint(), let b = r.varint() else { return false }
            x = x &+ Int32(truncatingIfNeeded: zigzag(a))
            y = y &+ Int32(truncatingIfNeeded: zigzag(b))
            return true
        }
        while let cmd = r.varint() {
            switch cmd & 7 {
            case 1:
                for _ in 0..<min(cmd >> 3, 100_000) {
                    if !current.isEmpty { parts.append(current); current = [] }
                    guard next(&r) else { break }
                    current.append(Point(x: x, y: y))
                }
            case 2:
                for _ in 0..<min(cmd >> 3, 100_000) {
                    guard next(&r) else { break }
                    current.append(Point(x: x, y: y))
                }
            case 7: if let first = current.first { current.append(first) }
            default: return parts
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    struct Reader {
        private let p: UnsafeRawBufferPointer
        private var i = 0
        init(_ p: UnsafeRawBufferPointer) { self.p = p }

        mutating func varint() -> UInt64? {
            var v: UInt64 = 0, shift: UInt64 = 0
            while i < p.count, shift < 64 {
                let b = p[i]; i += 1
                v |= UInt64(b & 0x7f) << shift
                if b < 0x80 { return v }
                shift += 7
            }
            return nil
        }
        mutating func key() -> (Int, Int)? { varint().map { (Int(truncatingIfNeeded: $0 >> 3), Int($0 & 7)) } }
        mutating func sub() -> Reader? {
            guard let n = varint(), n <= UInt64(p.count - i) else { return nil }
            defer { i += Int(n) }
            return Reader(UnsafeRawBufferPointer(rebasing: p[i..<(i + Int(n))]))
        }
        mutating func string() -> String? { sub().map { String(decoding: $0.p, as: UTF8.self) } }
        mutating func fixed32() -> UInt32? { fixed(4).map { UInt32(truncatingIfNeeded: $0) } }
        mutating func fixed64() -> UInt64? { fixed(8) }
        private mutating func fixed(_ n: Int) -> UInt64? {
            guard i + n <= p.count else { return nil }
            defer { i += n }
            return (0..<n).reduce(0) { $0 | UInt64(p[i + $1]) << UInt64(8 * $1) }
        }
        mutating func skip(_ wire: Int) -> Bool {
            switch wire {
            case 0: return varint() != nil
            case 1: return fixed(8) != nil
            case 2: return sub() != nil
            case 5: return fixed(4) != nil
            default: return false
            }
        }
    }
}
