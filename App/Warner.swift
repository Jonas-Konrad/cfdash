// SPDX-License-Identifier: AGPL-3.0-or-later
import Combine
import UserNotifications

/// Starts the speed camera app and checks whether it is still running.
///
/// iOS does not tell an app whether another one is running. CFDash therefore sends a silent notification that
/// triggers an automation in Shortcuts (iOS 27 or later): it starts the camera app and then runs
/// WarnerOnIntent. If the camera app does not respond, nothing arrives here either.
@MainActor
final class Warner: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var status = Heartbeat.Status.unknown
    @Published private(set) var denied = false
    /// Duration of the last answer in seconds.
    @Published private(set) var took: Double?
    @Published private(set) var waiting = false

    private var beat = Heartbeat()
    private var riding = false
    /// Some settings suppress silent notifications, then normal ones without a sound are used.
    private var loud = UserDefaults.standard.bool(forKey: "warnerLoud")
    private var sentLoud = false
    private let center = UNUserNotificationCenter.current()

    /// Name of the camera app as entered in the settings.
    var name: String { UserDefaults.standard.string(forKey: "warnerName").flatMap { $0.isEmpty ? nil : $0 } ?? tr("Speed camera app") }
    var enabled: Bool { UserDefaults.standard.bool(forKey: "warnerOn") }

    override init() {
        super.init()
        center.delegate = self
        // Before 0.6 CFDash knew only one camera app. Automations set up back then keep their notification.
        let d = UserDefaults.standard
        if enabled, d.string(forKey: "warnerName") == nil { d.set("Blitzer.de", forKey: "warnerName") }
    }

    func enable(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "warnerOn")
        beat = Heartbeat()
        took = nil
        refresh()
        guard on else { return }
        Task {
            denied = !((try? await center.requestAuthorization(options: [.alert])) ?? false)
            if !denied { ask() }
        }
    }

    /// CFDash was opened or the bike connected: ask right away, which starts the camera app.
    func begin() {
        guard enabled else { return }
        if let a = beat.asked, Date().timeIntervalSince(a) < 10 { return }
        beat.pause()
        ask()
    }

    func tick(riding now: Bool) {
        if riding, !now { beat.pause() }
        riding = now
        if enabled, now, beat.due(Date()) { ask() }
        refresh()
    }

    func ask() {
        beat.ask(Date())
        sentLoud = loud || beat.tries > 1
        let c = UNMutableNotificationContent()
        c.title = name
        c.body = tr("CFDash checks whether \(name) is running.")
        c.interruptionLevel = sentLoud ? .active : .passive
        c.threadIdentifier = "camera-app"
        center.removeDeliveredNotifications(withIdentifiers: ["camera-app"])
        center.add(UNNotificationRequest(identifier: "camera-app", content: c, trigger: nil)) { e in
            if let e { logLine("[CAMERA APP] notification failed: \(e.localizedDescription)") }
        }
        refresh()
    }

    /// The automation has started the camera app.
    func answered() {
        took = beat.answer(Date()) ?? took
        if sentLoud, !loud {
            loud = true
            UserDefaults.standard.set(true, forKey: "warnerLoud")
        }
        center.removeDeliveredNotifications(withIdentifiers: ["camera-app"])
        refresh()
    }

    func ended() {
        beat = Heartbeat()
        refresh()
    }

    private func refresh() {
        let s = beat.status(Date()), w = beat.open != nil
        if w != waiting { waiting = w }
        guard s != status else { return }
        status = s
        logLine("[CAMERA APP] \(s == .alive ? String(format: "running, answered after %.1f s", took ?? 0) : s == .lost ? "no answer" : "off")")
        DashHub.shared.update { $0.warner = s }
    }

    /// The notification must arrive even with the app open, otherwise it triggers nothing.
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.list] }
}
