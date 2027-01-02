// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Shared storage of the app, the share extension and the screen broadcast.
enum Group {
    static let id: String = {
        let own = Bundle.main.object(forInfoDictionaryKey: "CFDashGroup") as? String ?? ""
        func works(_ g: String) -> Bool { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) != nil }
        if works(own) { return own }
        // AltStore, Sideloadly and similar tools sign the app again and rename the group.
        let listed = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        return pick(listed + (profile.map(groups) ?? []), own: own).first(where: works) ?? own
    }()

    /// The groups of a provisioning profile, which is a signed container around a property list.
    static func groups(inProfile data: Data) -> [String] {
        guard let a = data.range(of: Data("<?xml".utf8)), let b = data.range(of: Data("</plist>".utf8), in: a.lowerBound..<data.endIndex),
              let p = try? PropertyListSerialization.propertyList(from: data[a.lowerBound..<b.upperBound], format: nil) as? [String: Any] else { return [] }
        return (p["Entitlements"] as? [String: Any])?["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// App and extensions have to choose the same group, so renamed versions of our own come first and the order is fixed.
    static func pick(_ all: [String], own: String) -> [String] {
        let all = Set(all).sorted()
        return all.filter { $0.contains(own) } + all.filter { !$0.contains(own) }
    }

    static let store = UserDefaults(suiteName: id) ?? .standard

    enum Signal: String { case shared, castStarted, castEnded }

    static func post(_ s: Signal) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName("\(id).\(s.rawValue)" as CFString), nil, nil, true)
    }

    private static var handlers: [String: () -> Void] = [:]

    /// Call only from the main thread. The signal arrives there as well.
    static func on(_ s: Signal, _ run: @escaping () -> Void) {
        let name = "\(id).\(s.rawValue)"
        handlers[name] = run
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
            guard let name = name?.rawValue as String? else { return }
            DispatchQueue.main.async { Group.handlers[name]?() }
        }, name as CFString, nil, .deliverImmediately)
    }

    /// Time stamp as a sign of life, because the other side can end without signing off.
    static func touch(_ key: String) { store.set(Date().timeIntervalSince1970, forKey: key) }
    static func fresh(_ key: String, within s: Double) -> Bool { Date().timeIntervalSince1970 - store.double(forKey: key) < s }
}
