// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Translated text. The English text is the key, "\(…)" becomes "%@".
/// To add a language, copy `Resources/de.lproj` and translate the right-hand side. It then shows up in the settings.
func tr(_ p: Phrase) -> String { Language.shared.text(p) }

struct Phrase: ExpressibleByStringInterpolation {
    var key = ""
    var values: [String] = []

    init(stringLiteral s: String) { key = s }
    init(stringInterpolation s: StringInterpolation) { key = s.key; values = s.values }

    struct StringInterpolation: StringInterpolationProtocol {
        var key = "", values: [String] = []
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ s: String) { key += s }
        mutating func appendInterpolation<T>(_ v: T) { key += "%@"; values.append("\(v)") }
    }

    /// Fills "%@" in order, "%2$@" picks a value by its number.
    static func fill(_ text: String, _ values: [String]) -> String {
        guard !values.isEmpty else { return text }
        var out = "", next = 0, rest = Substring(text)
        while let at = rest.firstIndex(of: "%") {
            out += rest[..<at]
            let tail = rest[rest.index(after: at)...]
            if tail.hasPrefix("@") {
                if next < values.count { out += values[next] }
                next += 1
                rest = tail.dropFirst()
            } else if let n = tail.first?.wholeNumberValue, tail.dropFirst().hasPrefix("$@") {
                if values.indices.contains(n - 1) { out += values[n - 1] }
                rest = tail.dropFirst(3)
            } else {
                out += "%"
                rest = tail
            }
        }
        return out + rest
    }
}

/// The language of the app: chosen in the settings, otherwise the one of the iPhone.
/// The app and its extensions share the choice. Shortcuts and permission prompts always follow the iPhone.
final class Language: @unchecked Sendable {
    static let shared = Language()
    private let lock = NSLock()
    private var table: [String: String] = [:]
    private var current = "en"

    init() { load() }

    var code: String { lock.withLock { current } }
    /// Words in the chosen language, the region (and with it the 24-hour clock) as set on the iPhone.
    var locale: Locale {
        let c = code, here = Locale.current
        if here.identifier.hasPrefix(c) { return here }
        return Locale(identifier: here.identifier.split(separator: "_").dropFirst().first.map { "\(c)_\($0.prefix(2))" } ?? c)
    }

    /// Codes of all translations in the app.
    static var all: [String] { Bundle.main.localizations.filter { $0 != "Base" }.sorted() }
    static func name(_ code: String) -> String { Locale(identifier: code).localizedString(forLanguageCode: code)?.localizedCapitalized ?? code }

    func text(_ p: Phrase) -> String { Phrase.fill(lock.withLock { table[p.key] } ?? p.key, p.values) }

    /// Reads the choice again, for example after it was changed in the settings.
    func load() {
        #if canImport(Darwin)
        let wanted = Group.store.string(forKey: "language") ?? ""
        let code = Self.all.contains(wanted) ? wanted : Bundle.main.preferredLocalizations.first ?? "en"
        let found = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: code)
            .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
        lock.withLock { current = code; table = found }
        #endif
    }
}
