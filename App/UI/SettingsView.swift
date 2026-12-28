// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: DashModel
    @EnvironmentObject private var nav: Navigator
    @AppStorage("theme") private var theme = "auto"
    @AppStorage("zoom") private var zoom = 1.0
    @AppStorage("showSpeed") private var showSpeed = false
    @AppStorage("northUp") private var northUp = false
    @AppStorage("mapDuringTurn") private var mapDuringTurn = true
    @AppStorage("auto") private var auto = true
    @AppStorage("buttons") private var buttons = true
    @AppStorage("weather") private var weather = true
    @AppStorage("hideCastMoving", store: Group.store) private var hide = false
    @AppStorage("language", store: Group.store) private var language = ""
    @AppStorage("units") private var units = Units.auto.rawValue
    @AppStorage("avoidTolls") private var avoidTolls = false
    private let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section { NavigationLink { BikeView() } label: { LabeledContent(tr("Motorcycle"), value: model.bike?.ssid ?? tr("Not set up")) } }
                Section {
                    Picker(tr("Language"), selection: $language) {
                        Text(tr("Same as iPhone")).tag("")
                        ForEach(Language.all, id: \.self) { Text(Language.name($0)).tag($0) }
                    }
                    Picker(tr("Units"), selection: $units) {
                        Text(tr("By country")).tag(Units.auto.rawValue)
                        Text(tr("Kilometres")).tag(Units.metric.rawValue)
                        Text(tr("Miles")).tag(Units.imperial.rawValue)
                    }
                } footer: { Text(tr("Voice guidance uses the same language. Road signs and the driving side follow the country you are in.")) }
                Section {
                    Picker(tr("Colours"), selection: $theme) { Text(tr("Follow the sun")).tag("auto"); Text(tr("Light")).tag("light"); Text(tr("Dark")).tag("dark") }
                    Picker(tr("Map scale"), selection: $zoom) { Text(tr("Close-up")).tag(0.7); Text(tr("Normal")).tag(1.0); Text(tr("Wide")).tag(1.5) }
                    Toggle(tr("North up"), isOn: $northUp)
                    Toggle(tr("GPS speed on the map"), isOn: $showSpeed)
                    Toggle(tr("Switch to the map before turns"), isOn: $mapDuringTurn)
                    Toggle(tr("Show rain and ice"), isOn: $weather)
                } header: { Text(tr("Display")) } footer: { Text(tr("Drop: when it will rain on your way. Snowflake: 3 °C or less, ice is possible. Both come from the weather forecast, not from a sensor.")) }
                Section {
                    Toggle(tr("Switch pages with the handlebar buttons"), isOn: $buttons)
                    NavigationLink(tr("Try the handlebar buttons")) { ButtonsView() }
                } footer: { Text(tr("Press ▲ twice quickly for the next page, ▼ twice for the previous one. A single press changes the volume as usual. The iPhone has to be connected to the bike over Bluetooth for this.")) }
                Section {
                    Toggle(tr("Voice guidance"), isOn: $nav.voice)
                    Toggle(tr("Avoid tolls"), isOn: $avoidTolls)
                } footer: { Text(tr("Speaks the turn instructions, for example into your helmet headset.")) }
                Section {
                    Toggle(tr("Connect when the app opens"), isOn: $auto)
                    NavigationLink(tr("Start automatically")) { AutomationView() }
                    NavigationLink(tr("Start speed camera app too")) { WarnerView() }
                }
                Section {
                    Toggle(tr("Hide the mirrored screen while riding"), isOn: $hide)
                } footer: { Text(tr("Off: The mirrored screen stays visible while riding, for example for routes from other apps. On: It is hidden once you set off and comes back when you stop.")) }
                Section { NavigationLink(tr("Offline map")) { OfflineView() } }
                if let r = model.lockResult {
                    Section(tr("Last run in the background")) {
                        LabeledContent(tr("Duration"), value: tr("\(Int(r.seconds) / 60) min \(Int(r.seconds) % 60) s"))
                        LabeledContent(tr("Frames per second"), value: String(format: "%.1f", r.fps))
                        LabeledContent(tr("Longest gap"), value: String(format: "%.1f s", r.longestGap))
                    }
                }
                Section {
                    ShareLink(tr("Share log"), item: LogExport(), preview: SharePreview("CFDash log"))
                } footer: {
                    Text(tr("Version \(version). Independent open source project, not affiliated with CFMOTO. Map © OpenStreetMap contributors, OpenFreeMap, OpenMapTiles. Search: Apple Maps. Routes: Valhalla/FOSSGIS. Weather: Open-Meteo (CC BY 4.0). Elevation: Open-Meteo (Copernicus DEM). For route, speed limit, elevation and weather, positions are sent to these services, rounded to about 1 km for the weather and about 100 m for the elevation. Country and place names come from Apple. Lean angle: calculated from GPS speed and the gyroscope of the iPhone. Connection based on OpenCfMoto and cfmoto-ios (AGPL-3.0)."))
                }
            }
            .navigationTitle(tr("Settings"))
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
            .onChange(of: [theme, "\(zoom)", "\(showSpeed)", "\(northUp)", "\(mapDuringTurn)", "\(buttons)", units]) { model.applySettings() }
            .onChange(of: language) { Language.shared.load() }
            .onDisappear { model.language = Language.shared.code }
        }
    }
}

struct AutomationView: View {
    @EnvironmentObject private var model: DashModel

    var body: some View {
        List {
            Section {
                if model.permission == .authorizedAlways {
                    Label(tr("Location is set to “Always”"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button(tr("Set location to “Always”")) { model.askAlways() }
                    Link(tr("Or change it in the iPhone settings"), destination: URL(string: UIApplication.openSettingsURLString)!)
                }
            } header: { Text(tr("1. Permission")) } footer: { Text(tr("Only this lets CFDash start by itself while the iPhone is locked. Location is used only once the bike is being connected.")) }
            Section {
                Text(tr("Open Shortcuts, tap Plus, “Edit”, then “Automation” (before iOS 27: Automation, Plus)"))
                Text(tr("Choose “Wi-Fi”, network \(model.bike?.ssid ?? "CFMOTO-…"), “Joins”"))
                Text(tr("Switch off the confirmation before running (before iOS 27: “Run Immediately”)"))
                Text(tr("Choose the action “Connect to the bike” from CFDash"))
                Link(tr("Open Shortcuts"), destination: URL(string: "shortcuts://")!)
            } header: { Text(tr("2. Create the automation")) } footer: {
                Text(tr("From then on: switch the ignition on and open the page with the QR code on the display. The iPhone stays in your pocket. The Wi-Fi has to be saved once with “Auto-Join”."))
            }
            Section(tr("Action button")) { Text(tr("“Next page on the display” can be put on the Action button of the iPhone or called with Siri: “Next page in CFDash”.")) }
        }
        .navigationTitle(tr("Start automatically"))
    }
}

/// Shows what the iPhone receives from the handlebar buttons.
struct ButtonsView: View {
    @EnvironmentObject private var model: DashModel
    @EnvironmentObject private var buttons: Buttons

    var body: some View {
        List {
            Section {
                Text(tr("Press ▲ or ▼ on the handlebar, or the volume buttons of the iPhone for a test."))
            } footer: { Text(tr("If nothing arrives from the handlebar, the iPhone is not paired with the bike over Bluetooth. At full or zero volume only the other direction responds.")) }
            Section(tr("Detected")) {
                if buttons.events.isEmpty { Text(tr("Nothing yet")).foregroundStyle(.secondary) }
                ForEach(buttons.events) { e in LabeledContent(e.text, value: e.time.formatted(date: .omitted, time: .standard)) }
            }
            Section { LabeledContent(tr("Page on the display"), value: model.page.title) }
        }
        .navigationTitle(tr("Handlebar buttons"))
        .onAppear { model.testingButtons = true }
        .onDisappear { model.testingButtons = false }
    }
}

struct WarnerView: View {
    @EnvironmentObject private var warner: Warner
    @State private var on = UserDefaults.standard.bool(forKey: "warnerOn")
    @AppStorage("warnerName") private var name = ""

    var body: some View {
        List {
            Section {
                LabeledContent(tr("App")) { TextField(tr("Speed camera app"), text: $name).multilineTextAlignment(.trailing).autocorrectionDisabled() }
                Toggle(tr("Start and check the app"), isOn: $on)
                    .onChange(of: on) { _, new in warner.enable(new) }
                if on, warner.denied {
                    Link(tr("Allow notifications for CFDash"), destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
                }
            } footer: {
                Text(tr("CFDash sends a silent notification when it opens, when it connects and every 3 minutes while riding. It triggers your automation, which starts \(warner.name) and reports back through the shortcut."))
            }
            Section {
                Text(tr("Open Shortcuts, tap Plus, then “Edit”"))
                Text(tr("Under “Automation” choose the trigger “Notification” and the app CFDash"))
                Text(tr("Switch off the confirmation before running at the trigger"))
                Text(tr("Action 1: the action of \(warner.name) that starts warning, or “Open App”"))
                Text(tr("Action 2: “Show speed camera app symbol” from CFDash"))
                Text(tr("Tap the info symbol and allow running while the iPhone is locked under “Privacy”"))
                Link(tr("Open Shortcuts"), destination: URL(string: "shortcuts://")!)
            } header: { Text(tr("Create the automation (iOS 27 or later)")) } footer: {
                Text(tr("The app needs location access set to “Always”. Please check whether speed camera apps are allowed in the country you ride in."))
            }
            if on {
                Section {
                    LabeledContent(warner.name, value: answer)
                    Button(tr("Check now")) { warner.ask() }
                } header: { Text(tr("Try it")) } footer: {
                    Text(tr("On the display: a camera means \(warner.name) has answered. Crossed out means there was no answer for 45 seconds. CFDash then keeps trying to start it."))
                }
            }
        }
        .navigationTitle(warner.name)
    }

    private var answer: String {
        switch warner.status {
        case .lost: return tr("No answer")
        case .alive where !warner.waiting: return warner.took.map { String(format: tr("Running, answered after %.1f s"), $0) } ?? tr("Running")
        default: return warner.waiting ? tr("Waiting for an answer …") : tr("Not checked yet")
        }
    }
}

struct OfflineView: View {
    @State private var km = 25.0
    @State private var progress: TileStore.Progress?
    @State private var usage = (tiles: 0, bytes: 0)
    @State private var job: Task<Void, Never>?
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                Picker(tr("Radius"), selection: $km) { ForEach([15.0, 25, 40], id: \.self) { Text("\(Int(Units.long($0 * 1000).rounded())) \(Units.long)") } }
                if let p = progress {
                    ProgressView(tr("\(p.done) of \(p.total) tiles"), value: Double(p.done), total: Double(max(1, p.total)))
                    Button(tr("Stop")) { job?.cancel() }
                } else {
                    Button(tr("Download surroundings")) { load() }.disabled(DashHub.shared.current.fix == nil)
                }
            } footer: { Text(tr("The map along a route is always stored automatically. Best done on Wi-Fi, the area lies around your current position.")) }
            Section {
                LabeledContent(tr("Stored"), value: "\(usage.bytes / 1_000_000) MB")
                Button(tr("Delete map"), role: .destructive) { asking = true }.disabled(usage.bytes == 0)
            }
        }
        .navigationTitle(tr("Offline map"))
        .confirmationDialog(tr("Delete the stored map?"), isPresented: $asking, titleVisibility: .visible) {
            Button(tr("Delete"), role: .destructive) { TileStore.shared.clear(); refresh() }
        } message: { Text(tr("Without internet the map then stays empty until it is loaded again.")) }
        .onAppear(perform: refresh)
    }

    private func refresh() { Task { usage = await Task.detached { TileStore.shared.usage() }.value } }

    private func load() {
        guard let c = DashHub.shared.current.fix?.coord else { return }
        progress = .init()
        job = Task {
            _ = await TileStore.shared.save(TileStore.area(c, km: km)) { p in Task { @MainActor in if progress != nil { progress = p } } }
            progress = nil
            refresh()
        }
    }
}
