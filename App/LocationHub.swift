// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreLocation

/// Location for map and speed. It also keeps the app active while the iPhone is locked.
@MainActor
final class LocationHub: NSObject, CLLocationManagerDelegate {
    enum Mode: String {
        case off
        /// Waiting for the bike: coarse location from cell towers, hardly any power use.
        case standby
        case full
    }

    private let manager = CLLocationManager()
    private(set) var mode = Mode.off
    var onFix: ((CLLocation) -> Void)?
    var onStatus: ((CLAuthorizationStatus) -> Void)?
    var authorization: CLAuthorizationStatus { manager.authorizationStatus }
    var last: CLLocation? { manager.location }

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    func set(_ new: Mode) {
        guard new != mode else { return }
        logLine("[GPS] \(new == .full ? "precise" : new == .standby ? "low power" : "off")")
        mode = new
        if manager.authorizationStatus == .notDetermined, new != .off { manager.requestWhenInUseAuthorization() } else { apply() }
    }

    /// "Always" allows starting from the Shortcuts automation without unlocking the iPhone.
    func askAlways() { manager.requestAlwaysAuthorization() }

    private func apply() {
        guard mode != .off, [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else {
            manager.stopUpdatingLocation()
            manager.allowsBackgroundLocationUpdates = false
            return
        }
        manager.desiredAccuracy = mode == .full ? kCLLocationAccuracyBestForNavigation : kCLLocationAccuracyKilometer
        manager.distanceFilter = kCLDistanceFilterNone
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        MainActor.assumeIsolated {
            onStatus?(manager.authorizationStatus)
            apply()
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations list: [CLLocation]) {
        MainActor.assumeIsolated {
            for l in list where l.horizontalAccuracy >= 0 && abs(l.timestamp.timeIntervalSinceNow) < 10 { onFix?(l) }
        }
    }

    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        logLine("[GPS] \(error.localizedDescription)")
    }
}
