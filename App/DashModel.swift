// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreLocation
import NetworkExtension
import SwiftUI

/// Ties together connection, location, route, music and ride recording.
@MainActor
final class DashModel: ObservableObject {
    static let shared = DashModel()

    enum LinkState { case off, waiting, connected, casting }

    @Published private(set) var bike = BikeStore.load()
    @Published private(set) var state = LinkState.off
    @Published private(set) var status = tr("Ready")
    @Published private(set) var permission = CLAuthorizationStatus.notDetermined
    @Published var scanError: String?
    @Published private(set) var lockResult: LockTest.Result?
    @Published var page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .map {
        didSet { UserDefaults.standard.set(page.rawValue, forKey: "page"); applySettings() }
    }

    let navigator = Navigator()
    let spotify = Spotify()
    let rides = RideStore()
    let buttons = Buttons()
    let warner = Warner()
    @Published private(set) var parked = Parked.load()
    /// Changing it redraws all views in the new language.
    @Published var language = Language.shared.code
    private var countryAt: Coord?
    private var countryAsked = Date.distantPast
    private let lean = LeanHub()
    private let weather = Weather()
    private let location = LocationHub()
    private let link = BikeLink(role: "app") { w, h, _, sink in DashFrameSource(width: w, height: h, sink: sink) }
    private let lockTest = LockTest()
    private let phaseName = PhaseName()
    private var timer: Timer?
    private var ticks = 0
    private var active = false
    private var waitingSince: Date?
    private var fakeHost = ""
    private var demo: Demo?

    private init() {
        UserDefaults.standard.register(defaults: ["auto": true, "mapDuringTurn": true, "zoom": 1.0, "theme": "auto", "buttons": true, "weather": true, "bends": true])
        Country.current = Country(UserDefaults.standard.string(forKey: "country") ?? Locale.current.region?.identifier ?? "")
        UIDevice.current.isBatteryMonitoringEnabled = true
        permission = location.authorization
        link.onStatus = { @Sendable [weak self] text in Task { @MainActor in self?.status = text } }
        link.onLink = { @Sendable [weak self] up in Task { @MainActor in self?.linkChanged(up) } }
        link.onFrameSent = { @Sendable [lockTest] repeated in lockTest.frame(repeated: repeated) }
        link.stateProvider = { @Sendable [phaseName] in phaseName.value }
        location.onStatus = { [weak self] s in self?.permission = s }
        location.onFix = { [weak self] l in self?.moved(l) }
        buttons.onStep = { [weak self] by in
            guard let self else { return }
            self.step(by)
            DashHub.shared.toast(self.page.title, seconds: 1.6)
        }
        buttons.onFuel = { [weak self] in
            guard let self, !self.testingButtons else { return }
            self.navigator.toggleFuel()
        }
        navigator.onSpoken = { [weak self] in self?.buttons.resume() }
        navigator.needFix = { [weak self] in self?.location.set(.full) }
        Group.on(.shared) { [weak self] in self?.takeShared() }
        Group.on(.castStarted) { [weak self] in self?.castStarted() }
        Group.on(.castEnded) { [weak self] in self?.castEnded() }
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Group.id) == nil { logLine("!! shared storage is missing, share menu and screen mirroring will not work") }
        applySettings()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if UserDefaults.standard.bool(forKey: "demo") { demo = Demo(self) } else { navigator.restore() }
        // "-fakedash 127.0.0.1" connects to the simulated display.
        fakeHost = UserDefaults.standard.string(forKey: "fakedash") ?? ""
        if !fakeHost.isEmpty { start() }
    }

    // MARK: Settings

    func applySettings() {
        let d = UserDefaults.standard, page = page
        Units.choice = Units(rawValue: d.string(forKey: "units") ?? "") ?? .auto
        DashHub.shared.update { s in
            s.page = page
            s.showSpeed = d.bool(forKey: "showSpeed")
            s.zoom = d.double(forKey: "zoom")
            s.mapDuringTurn = d.bool(forKey: "mapDuringTurn")
            s.northUp = d.bool(forKey: "northUp")
        }
        updateTheme()
        updateButtons()
    }

    /// Next or previous page, wrapping around at the end.
    func step(_ by: Int) {
        let all = Page.allCases, i = all.firstIndex(of: page) ?? 0
        page = all[(i + by + all.count) % all.count]
    }

    /// Runs only with a connected bike or on the try-out page.
    var testingButtons = false { didSet { updateButtons() } }
    private func updateButtons() {
        (state == .connected && UserDefaults.standard.bool(forKey: "buttons")) || testingButtons ? buttons.start() : buttons.stop()
    }

    private func updateTheme() {
        let theme = UserDefaults.standard.string(forKey: "theme")
        let c = DashHub.shared.current.fix?.coord ?? Coord(lat: 48, lon: 10)
        let night = theme == "dark" || theme != "light" && !Sun.isUp(c, Date())
        DashHub.shared.update { $0.night = night }
    }

    // MARK: Motorcycle

    func scanned(_ text: String) -> Bool {
        guard let qr = BikeQR(text) else {
            scanError = tr("This QR code does not contain a bike Wi-Fi.")
            return false
        }
        guard BikeStore.save(qr) else {
            scanError = tr("The Wi-Fi credentials could not be saved.")
            return false
        }
        scanError = nil
        bike = qr
        logLine("QR read: model=\(qr.modelId ?? "?") action=\(qr.action ?? "?") WiFiDirect=\(qr.isWifiDirect)")
        return true
    }

    func forget() {
        disconnect()
        BikeStore.delete()
        bike = nil
    }

    // MARK: Connection

    func connect() {
        guard state == .off else { return }
        #if HOTSPOT
        guard let bike else { return }
        let config = bike.password.isEmpty
            ? NEHotspotConfiguration(ssid: bike.ssid)
            : NEHotspotConfiguration(ssid: bike.ssid, passphrase: bike.password, isWEP: false)
        NEHotspotConfigurationManager.shared.apply(config) { error in
            if let error { logLine("[WIFI] \(error.localizedDescription)") }
        }
        #endif
        start()
    }

    private func start() {
        lockResult = nil
        waitingSince = Date()
        location.set(.full)
        state = link.start(manualBikeIp: fakeHost) ? .waiting : .off
        if state == .off, !active { location.set(.off) }
    }

    func disconnect() {
        let was = state
        link.stop()
        state = .off
        waitingSince = nil
        Net.onBike = false
        if was == .connected || was == .casting { rideEnded() }
        rides.finish()
        updateButtons()
        location.set(active ? .full : .off)
    }

    private func linkChanged(_ up: Bool) {
        guard state == .waiting || state == .connected else { return }
        guard up != (state == .connected) else { return }
        state = up ? .connected : .waiting
        waitingSince = up ? nil : Date()
        Net.onBike = up
        if up {
            warner.begin()
            location.set(.full)
            lean.start()
            if parked != nil { parked = nil; Parked.save(nil) }
            if Signature.warns(Signature.end) { DashHub.shared.toast(tr("CFDash has to be installed again soon"), seconds: 8) }
        } else {
            rideEnded()
            rides.finish()
        }
        updateButtons()
    }

    /// Bike switched off: remember where it is parked, stop the gyroscope.
    private func rideEnded() {
        lean.stop()
        guard let f = DashHub.shared.current.fix, Date().timeIntervalSince(f.time) < 60, f.accuracy < 60 else { return }
        parked = Parked(coord: f.coord, time: Date())
        Parked.save(parked)
    }

    // MARK: Screen broadcast

    private func castStarted() {
        guard state != .casting else { return }
        logLine("[BROADCAST] screen goes to the display, own picture paused")
        link.stop()
        state = .casting
        Net.onBike = true
        location.set(.full)
        lean.start()
        updateButtons()
    }

    private func castEnded() {
        guard state == .casting else { return }
        logLine("[BROADCAST] ended, own picture returns")
        start()
    }

    // MARK: Clock

    private func tick() {
        ticks += 1
        Group.touch("alive")
        spotify.wanted = state == .connected || active
        spotify.tick()
        if state == .casting, ticks % 5 == 0, !Group.fresh("cast", within: 12) { castEnded() }
        if state != .casting, active, Group.fresh("cast", within: 4) { castStarted() }
        // Without a display, use low-power location after 30 s and stop completely after 45 min.
        if state == .waiting, let since = waitingSince, !active {
            let waited = Date().timeIntervalSince(since)
            if waited > 45 * 60 {
                logLine("no bike for 45 min, standby ended")
                disconnect()
            } else if waited > 30, location.mode == .full { location.set(.standby) }
        }
        warner.tick(riding: state == .connected || state == .casting)
        if ticks % 3 == 0 { updateStreet() }
        weather.tick(UserDefaults.standard.bool(forKey: "weather") && (state == .connected || active))
        if ticks % 60 == 1 {
            updateTheme()
            let b = Double(UIDevice.current.batteryLevel), charging = UIDevice.current.batteryState != .unplugged
            DashHub.shared.update { $0.battery = b < 0 || charging ? 1 : b }
        }
    }

    private func moved(_ l: CLLocation) {
        guard demo == nil, l.horizontalAccuracy < 200 else { return }
        update(Fix(coord: Coord(lat: l.coordinate.latitude, lon: l.coordinate.longitude), speed: max(0, l.speed), course: l.course,
                   accuracy: l.horizontalAccuracy, altitude: l.verticalAccuracy > 0 && l.verticalAccuracy < 20 ? l.altitude : nil, time: l.timestamp))
    }

    func update(_ f: Fix) {
        let first = DashHub.shared.current.fix == nil
        DashHub.shared.update { $0.fix = f }
        if first { updateTheme() }
        navigator.update(f)
        lean.add(f)
        updateCountry(f.coord)
        // Rides are recorded only with the bike, not on a walk with the app open.
        if state == .connected || state == .casting { record(f) }
        if state == .casting {
            Group.store.set(f.speed, forKey: "speed")
            Group.touch("speedAt")
        }
    }

    /// Signs, units and driving side follow the country. Asked again every 5 km, so it changes soon after a border.
    private func updateCountry(_ c: Coord) {
        guard demo == nil, countryAt.map({ Geo.distance($0, c) > 5000 }) ?? true, Date().timeIntervalSince(countryAsked) > 90 else { return }
        countryAsked = Date()
        Task {
            let place = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.lat, longitude: c.lon)).first
            guard let code = place?.isoCountryCode else { return }
            countryAt = c
            guard Country(code) != Country.current else { return }
            Country.current = Country(code)
            UserDefaults.standard.set(code, forKey: "country")
            logLine("[COUNTRY] \(code)")
        }
    }

    /// Shown above the bike and on shared images.
    var bikeName: String {
        [UserDefaults.standard.string(forKey: "bikeName"), Bundle.main.object(forInfoDictionaryKey: "CFDashBike") as? String]
            .compactMap { $0 }.first { !$0.isEmpty } ?? "CFMOTO"
    }

    func record(_ f: Fix) { rides.add(f, lean: lean.takePeaks()) }

    private func updateStreet() {
        let s = DashHub.shared.current
        guard s.tracker == nil, let c = s.fix?.coord, state == .connected || active else { return }
        Task.detached(priority: .utility) {
            let w = Geo.world(c)
            let name = TileStore.shared.best(TileID.at(w, z: TileStore.maxZoom))?.street(at: w, metersPerWorld: Geo.metersPerWorld(c.lat)) ?? ""
            DashHub.shared.update { $0.street = name }
        }
    }

    // MARK: Share menu

    /// The share extension stores the link and signals the app, even when CFDash is in the background.
    func takeShared() {
        guard let text = Group.store.string(forKey: "sharedText") else { return }
        Group.store.removeObject(forKey: "sharedText")
        navigator.open(text)
        if page != .map, page != .split { page = .map }
    }

    // MARK: Files

    /// A GPX tour or a backup of the rides, opened from another app or chosen in CFDash.
    func open(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data else { return navigator.complain(tr("The file could not be read.")) }
        if (try? RideBackup.read(data)) != nil {
            Task {
                let n = try? await rides.restore(data)
                navigator.complain(n == nil ? tr("The file could not be read.") : tr("\(n ?? 0) rides added"))
            }
        } else if let t = GPX.read(data, name: url.deletingPathExtension().lastPathComponent) {
            navigator.add(t)
            if page != .map, page != .split { page = .map }
        } else { navigator.complain(tr("This file contains no tour.")) }
    }

    // MARK: Foreground and background

    func phaseChanged(_ phase: ScenePhase) {
        guard phase != .inactive else { return }
        let now = phase == .active
        guard now != active || !now else { return }
        active = now
        phaseName.value = now ? "active" : "background"
        H264Encoder.noteAppTransition()
        if now {
            if let r = lockTest.leaveBackground(), state == .connected {
                lockResult = r
                logLine(String(format: "[LOCKTEST] %.0f s, %d new frames (%.1f/s), %d repeated, longest gap %.1f s",
                               r.seconds, r.fresh, r.fps, r.repeated, r.longestGap))
            }
            link.appBecameActive()
            warner.begin()
            takeShared()
            if permission != .notDetermined || bike != nil { location.set(.full) }
            if state == .off, bike != nil, UserDefaults.standard.bool(forKey: "auto"), !Group.fresh("cast", within: 4) { connect() }
        } else {
            if state == .connected { lockTest.enterBackground() }
            if state == .off, navigator.phase != .active { location.set(.off) }
        }
    }

    func askAlways() { location.askAlways() }
}

/// Where the bike was last parked.
struct Parked: Codable {
    var coord: Coord
    var time: Date
    static func load() -> Parked? { UserDefaults.standard.data(forKey: "parked").flatMap { try? JSONDecoder().decode(Parked.self, from: $0) } }
    static func save(_ p: Parked?) { UserDefaults.standard.set(p.flatMap { try? JSONEncoder().encode($0) }, forKey: "parked") }
}

final class PhaseName: @unchecked Sendable {
    private let lock = NSLock()
    private var name = "active"
    var value: String {
        get { lock.withLock { name } }
        set { lock.withLock { name = newValue } }
    }
}
