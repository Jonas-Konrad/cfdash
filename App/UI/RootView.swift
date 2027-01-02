// SPDX-License-Identifier: AGPL-3.0-or-later
import Contacts
import MapKit
import SwiftUI

/// Full-screen map with a pull-up card in front for everything else.
struct RootView: View {
    @EnvironmentObject private var model: DashModel
    @EnvironmentObject private var nav: Navigator
    @StateObject private var shell = Shell()

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topTrailing) {
                AppleMap(hits: shell.hits, selected: $shell.selected, routes: planning ? nav.planRoutes : shell.track.isEmpty ? nav.routes : [], chosen: planning ? nav.planChoice : nav.selected, focus: shell.focus,
                         style: shell.look, track: shell.track, scrub: shell.scrub, live: planning ? nil : nav.live,
                         parked: model.state == .connected ? nil : model.parked?.coord, following: $shell.following,
                         inset: shell.detent == Shell.low ? 92 : g.size.height * 0.52,
                         onRoute: { if planning { nav.pick($0) } else { nav.choose($0) } }, onRegion: { shell.region = $0 })
                    .ignoresSafeArea()
                    .accessibilityLabel(tr("Map"))
                tools.padding(.trailing, 14).padding(.top, 6)
            }
        }
        .sheet(isPresented: .constant(true)) {
            Panel()
                .environmentObject(shell)
                .presentationDetents([Shell.low, Shell.mid, .large], selection: $shell.detent)
                .presentationBackgroundInteraction(.enabled(upThrough: Shell.mid))
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled()
        }
        .onChange(of: shell.selected) { _, new in
            if new != nil, shell.screen != .place { shell.show(.place) } else if new == nil, shell.hits.isEmpty, !shell.busy, shell.screen == .place { shell.show(.home) }
        }
        .onChange(of: shell.screen) { old, new in
            // The comparison only runs while its view is open.
            if case .plan = old { nav.endCompare() }
            if case .plan = new { shell.hits = []; shell.selected = nil; shell.following = false }
        }
        .onChange(of: nav.phase) { old, new in
            // A new route opens its view, and closing it returns.
            if case .loading = old, new == .active, nav.onTour || shell.screen == .place || shell.screen == .search { shell.hits = []; shell.selected = nil; shell.show(.route, Shell.mid); shell.focus += 1 }
            if new == .idle, shell.screen == .route { shell.home() }
        }
        .task { await tests() }
    }

    private var planning: Bool { if case .plan = shell.screen { return true }; return false }

    /// Vertical glass bar at the top right.
    private var tools: some View {
        VStack(spacing: 0) {
            tool(shell.look == .standard ? "map" : "globe.europe.africa.fill", shell.look == .standard ? tr("Show satellite image") : tr("Show map")) { shell.look = shell.look == .standard ? .satellite : .standard }
            tool(shell.following ? "location.fill" : "location", tr("Follow my position")) { shell.following.toggle() }
            if !nav.routes.isEmpty { tool("point.topleft.down.to.point.bottomright.curvepath", tr("Show whole route")) { shell.following = false; shell.hits = []; shell.selected = nil; shell.focus += 1 } }
            tool("fuelpump", tr("Find fuel stations")) { shell.fuel() }
        }
        .padding(.vertical, 4)
        .glass(Capsule())
        .animation(.glide, value: nav.routes.isEmpty)
        .sensoryFeedback(.selection, trigger: shell.look)
        .sensoryFeedback(.selection, trigger: shell.following)
    }

    private func tool(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(.glide) { action() } } label: {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(Color.ink).frame(width: 48, height: 48)
                .contentTransition(.symbolEffect(.replace)).contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityLabel(label)
        .transition(.scale.combined(with: .opacity))
    }

    /// For the screenshot test: "-view route", "-find Fuel", "-view tour".
    private func tests() async {
        let d = UserDefaults.standard
        if let q = d.string(forKey: "find") {
            try? await Task.sleep(for: .seconds(4))
            let r = MKLocalSearch.Request()
            r.naturalLanguageQuery = q
            shell.search(r)
            try? await Task.sleep(for: .seconds(3))
            shell.selected = shell.hits.first
        }
        guard let page = d.string(forKey: "view") else { return }
        for _ in 0..<40 where nav.live == nil { try? await Task.sleep(for: .milliseconds(200)) }
        func ride() -> Shell.Screen { model.rides.rides.first { $0.to != nil }.map { .ride($0.id) } ?? .home }
        switch page {
        case "follow": shell.detent = Shell.low; try? await Task.sleep(for: .seconds(1)); shell.following = true
        case "small": shell.detent = Shell.low
        case "large": shell.detent = .large
        case "route": shell.show(.route, Shell.mid)
        case "route-large": shell.show(.route, .large)
        case "music": shell.open(.music)
        case "pass": shell.open(.pass)
        case "ride": shell.show(ride(), Shell.mid)
        case "ride-large": shell.show(ride(), .large)
        case "search": shell.show(.search, .large)
        case "settings": shell.settings = true
        case "plan", "loop":
            // The comparison takes a while, so the picture waits for it.
            let goal = Place(name: "Bolzano", detail: "", coord: Coord(lat: 46.4983, lon: 11.3548))
            shell.show(.plan(page == "plan" ? goal : nil), d.bool(forKey: "half") ? Shell.mid : .large)
            if page == "loop", !d.bool(forKey: "wishes") { nav.compare(.loop(length: 120_000, heading: nil)) }
        case "tour":
            // One pass through all views, so the transitions can be seen in the video.
            for step in 0..<9 {
                try? await Task.sleep(for: .seconds(2.2))
                switch step {
                case 0: withAnimation(.glide) { shell.detent = Shell.low }
                case 1: withAnimation(.glide) { shell.detent = Shell.mid }
                case 2: shell.show(.route, Shell.mid)
                case 3: withAnimation(.glide) { shell.detent = .large }
                case 4: shell.show(.home, Shell.mid)
                case 5: shell.show(ride(), Shell.mid)
                case 6: shell.show(.home, Shell.mid)
                case 7: shell.open(.music)
                default: shell.open(.pass)
                }
            }
        default: break
        }
    }
}

/// Shows on the iPhone what the display shows. The iPhone itself blends from page to page, at its full frame rate.
struct Preview: View {
    @EnvironmentObject private var model: DashModel
    @State private var shot: Shot?
    @State private var artist = Artist()
    @Environment(\.scenePhase) private var phase

    fileprivate struct Shot { var image: UIImage; var page: Page; var turn = 0 }
    private struct Wake: Equatable { var phase: ScenePhase; var page: Page }

    /// Draws one picture after the other, also when a page change interrupts the wait.
    fileprivate actor Artist {
        private let renderer: DashRenderer = { let r = DashRenderer(); r.fades = false; return r }()
        func draw(_ s: DashState) -> Shot? { Preview.render(renderer, s).map { Shot(image: $0, page: renderer.pageShown) } }
    }

    var body: some View {
        ZStack {
            Color.black
            // The new page fades in above the old one, which only goes afterwards. Otherwise the black behind them would shine through.
            if let shot {
                Image(uiImage: shot.image).resizable().scaledToFit().id(shot.turn).zIndex(Double(shot.turn + 1))
                    .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.02).delay(0.32))))
            }
        }
        .aspectRatio(800 / 384, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Preview of the display"))
        // In the background only the bike's display is drawn, the preview rests. A new page is drawn at once.
        .task(id: Wake(phase: phase, page: model.page)) {
            while !Task.isCancelled, phase == .active {
                let drawn = await artist.draw(DashHub.shared.current)
                if Task.isCancelled { return }
                if var new = drawn {
                    let turned = shot.map { $0.page != new.page } ?? false
                    new.turn = (shot?.turn ?? 0) + (turned ? 1 : 0)
                    withAnimation(turned ? .easeInOut(duration: 0.32) : nil) { shot = new }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    nonisolated static func render(_ r: DashRenderer, _ s: DashState) -> UIImage? {
        let w = Int(800 * Draw.detail), h = Int(384 * Draw.detail)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: Draw.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        r.draw(c, width: w, height: h, state: s)
        return c.makeImage().map { UIImage(cgImage: $0) }
    }
}
