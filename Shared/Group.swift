// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Shared storage of the app, the share extension and the screen broadcast.
enum Group {
    static let id = Bundle.main.object(forInfoDictionaryKey: "CFDashGroup") as? String ?? ""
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
