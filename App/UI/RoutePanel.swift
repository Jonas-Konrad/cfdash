// SPDX-License-Identifier: AGPL-3.0-or-later
import Charts
import SwiftUI

/// The current route: next instruction, timeline, elevation, weather and fuel stations on the way.
struct RoutePanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var nav: Navigator
    var space: Namespace.ID
    @State private var open = false
    @State private var fuel: [(place: Place, ahead: Double)]?
    @State private var looking = false
    @State private var steps: [Journey.Step] = []

    private var route: Route? { nav.routes.indices.contains(nav.selected) ? nav.routes[nav.selected] : nil }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(over: over, title: tr("To \(nav.destination)")) {
                if let l = nav.live {
                    ShareLink(item: tr("I am on my motorcycle to \(nav.destination) and should arrive around \(l.arrival.formatted(date: .omitted, time: .shortened)).")) { RoundIcon(icon: "square.and.arrow.up") }
                        .buttonStyle(.press).accessibilityLabel(tr("Share arrival"))
                }
                RoundButton(icon: "xmark", label: tr("Close")) { shell.home() }
            }
            Pane {
                if case .loading(let t) = nav.phase { Card { HStack(spacing: 12) { ProgressView(); Text(t).font(.headline) } } }
                if let l = nav.live { next(l) }
                choices
                if !nav.sky.isEmpty { weather }
                if nav.heights.count > 2 { profile }
                timeline
                stations
                tiles
            }
        }
        .task(id: route?.length) {
            guard let r = route else { return }
            fuel = nil
            steps = Journey.steps(r, along: RouteTracker(r).along)
        }
    }

    private var over: String {
        guard let r = route else { return tr("Route") }
        return "\(Format.duration(r.duration)) · \(Format.distanceText(r.length))" + (r.name.isEmpty ? "" : tr(" · via \(r.name)"))
    }

    private func next(_ l: Navigator.Live) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: l.turn?.icon ?? "arrow.up").font(.title2.weight(.heavy)).foregroundStyle(Color.onBrand)
                    .frame(width: 58, height: 58).background(Color.brand, in: RoundedRectangle(cornerRadius: 18, style: .continuous)).contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 0) {
                    Text(l.offRoute ? tr("Off route") : Format.distanceText(l.distance)).font(.system(.largeTitle, design: .rounded).weight(.heavy)).foregroundStyle(Color.ink).contentTransition(.numericText(countsDown: true)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(l.street).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .animation(.glide, value: l.distance)
            RouteTimes(start: nav.started, end: l.arrival, share: l.share)
        }
        .padding(16)
        .background { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.surface).matchedGeometryEffect(id: "route", in: space) }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.hairline, lineWidth: 1))
    }

    @ViewBuilder private var choices: some View {
        if nav.routes.count > 1 {
            HStack(spacing: 8) {
                ForEach(Array(nav.routes.enumerated()), id: \.offset) { i, r in
                    let on = i == nav.selected
                    Button { withAnimation(.glide) { nav.choose(i) } } label: {
                        VStack(spacing: 1) {
                            Text(Format.duration(r.duration)).font(.system(.headline, design: .rounded).weight(.bold))
                            Text(Format.distanceText(r.length)).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 54).foregroundStyle(on ? Color.onInk : Color.ink)
                        .background(on ? Color.ink : Color.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.press).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        StylePicker()
        if let p = nav.packing { ProgressView(tr("Storing the map of the route"), value: Double(p.done), total: Double(max(1, p.total))).font(.footnote).padding(.horizontal, 4) }
    }

    // MARK: Along the route

    private var weather: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Weather on the way")).font(.headline)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(nav.sky.enumerated()), id: \.offset) { i, s in
                    let look = Journey.look(s.code, night: !Sun.isUp(nav.live?.coord ?? Coord(lat: 48, lon: 11), s.time))
                    VStack(spacing: 6) {
                        Text(s.time.formatted(date: .omitted, time: .shortened)).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6).opacity(0.85)
                        Image(systemName: look.icon).symbolRenderingMode(.multicolor).font(.title3).frame(height: 28)
                        Text("\(Int(s.temp.rounded()))°").font(.system(.title3, design: .rounded).weight(.heavy))
                        Label("\(s.chance) %", systemImage: "drop.fill").labelStyle(.titleOnly).font(.caption.weight(.semibold)).opacity(s.chance >= 30 ? 1 : 0.65)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(i == 0 ? tr("Here") : tr("After \(Format.distanceText(s.meters))")), " + tr("\(look.word), \(Int(s.temp.rounded())) degrees, chance of rain \(s.chance) percent"))
                }
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        // Dusk colours, white is easy to read everywhere on them.
        .background(LinearGradient(colors: [Color(red: 0.19, green: 0.20, blue: 0.46), Color(red: 0.40, green: 0.29, blue: 0.56), Color(red: 0.62, green: 0.33, blue: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var profile: some View {
        let c = Journey.climb(nav.heights), top = nav.heights.map(\.height).max() ?? 0, low = nav.heights.map(\.height).min() ?? 0
        let at = nav.live?.done ?? 0, here = nav.heights.min { abs($0.meters - at) < abs($1.meters - at) }
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("Elevation profile")).font(.headline).foregroundStyle(Color.ink)
                    Spacer()
                    Text(tr("Highest point \(Int(top)) m")).font(.subheadline).foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(Array(nav.heights.enumerated()), id: \.offset) { _, h in
                        AreaMark(x: .value("km", Units.long(h.meters)), yStart: .value("Ground", low - 40), yEnd: .value(tr("Altitude"), h.height)).foregroundStyle(LinearGradient(colors: [Color.brand.opacity(0.35), Color.brand.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("km", Units.long(h.meters)), y: .value(tr("Altitude"), h.height)).foregroundStyle(Color.brand).lineStyle(.init(lineWidth: 3, lineCap: .round))
                    }
                    if let here { PointMark(x: .value("km", Units.long(at)), y: .value(tr("Altitude"), here.height)).foregroundStyle(Color.ink).symbolSize(120) }
                }
                .chartYScale(domain: (low - 40)...(top + 40)).chartXScale(domain: 0...max(1, Units.long(nav.heights.last?.meters ?? 1000)))
                .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
                .frame(height: 130)
                .accessibilityLabel(tr("Elevation profile of the route"))
                HStack {
                    Stat(value: "\(Int(c.up / 10) * 10)", unit: "m", label: tr("up"))
                    Stat(value: "\(Int(c.down / 10) * 10)", unit: "m", label: tr("down"))
                    Stat(value: route.map { curves($0) } ?? "", label: tr("Route"))
                }
            }
        }
    }

    private func curves(_ r: Route) -> String { r.curviness > 220 ? tr("Very twisty") : r.curviness > 110 ? tr("Twisty") : tr("Straight") }

    // MARK: Timeline

    private var timeline: some View {
        let live = nav.live, begin = nav.started
        let current = live?.step
        let ahead = steps.filter { $0.id >= (current ?? 0) }
        let shown = open ? steps : Array(ahead.prefix(4)) + (ahead.count > 4 ? [ahead.last].compactMap { $0 } : [])
        let hidden = steps.count - shown.count
        return Card {
            VStack(alignment: .leading, spacing: 0) {
                Text(tr("Steps")).font(.headline).foregroundStyle(Color.ink).padding(.bottom, 10)
                ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                    let past = s.id < (current ?? 0), now = s.id == current
                    HStack(alignment: .top, spacing: 12) {
                        ZStack(alignment: .top) {
                            if i < shown.count - 1 { Rectangle().fill(past ? Color.ink.opacity(0.18) : Color.brand).frame(width: 4).padding(.top, 15) }
                            Image(systemName: s.turn.icon).font(.system(size: s.turn == .start ? 8 : 13, weight: .bold)).foregroundStyle(past ? Color.ink : Color.onBrand)
                                .frame(width: 30, height: 30).background(past ? Color.ground : Color.brand, in: Circle()).overlay(Circle().stroke(Color.surface, lineWidth: 3))
                        }
                        .frame(width: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.turn == .destination ? nav.destination : s.turn == .start ? tr("Start") : s.title).font(now ? .headline : .subheadline.weight(.semibold)).foregroundStyle(past ? Color.secondary : Color.ink).lineLimit(2)
                            Text(now && live != nil ? tr("Next in \(Format.distanceText(live!.distance))") : tr("at \(Format.decimal(Units.long(s.meters))) \(Units.long)")).font(.footnote).foregroundStyle(now ? Color.brand : .secondary)
                        }
                        .padding(.top, 4).padding(.bottom, i < shown.count - 1 ? 16 : 0)
                        Spacer(minLength: 4)
                        Text(time(s, begin, live)).font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit().foregroundStyle(past ? Color.secondary : Color.ink).padding(.top, 5)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .transition(.opacity)
                }
                if hidden > 0 || open {
                    Button { withAnimation(.glide) { open.toggle() } } label: {
                        HStack { Text(open ? tr("Show less") : tr("All \(steps.count) steps")); Spacer(); Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0)) }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand).frame(minHeight: 44)
                    }
                    .buttonStyle(.press).padding(.top, 6)
                }
            }
        }
    }

    /// Ahead counts the remaining time from now, behind it the planned time.
    private func time(_ s: Journey.Step, _ begin: Date, _ l: Navigator.Live?) -> String {
        guard let l, let r = route, s.meters > l.done else { return s.turn == .start ? begin.formatted(date: .omitted, time: .shortened) : "" }
        return Date().addingTimeInterval((s.meters - l.done) * r.duration / max(1, r.length)).formatted(date: .omitted, time: .shortened)
    }

    // MARK: Fuel stations

    private var stations: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(tr("Fuel stations along the route"), systemImage: "fuelpump.fill").font(.headline).foregroundStyle(Color.ink)
                    Spacer()
                    if looking { ProgressView() }
                }
                if let fuel {
                    if fuel.isEmpty { Text(tr("No fuel station found right on the rest of the route.")).font(.subheadline).foregroundStyle(.secondary) }
                    ForEach(Array(fuel.prefix(5).enumerated()), id: \.offset) { _, f in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.place.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).lineLimit(1)
                                Text(tr("in \(Format.distanceText(max(20, f.ahead)))") + (f.place.detail.isEmpty ? "" : " · \(f.place.detail)")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            RoundButton(icon: "plus", label: tr("Add \(f.place.name) as a stop")) { nav.addStop(f.place) }
                        }
                    }
                } else {
                    Button { find() } label: { Text(tr("Search")).font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 48).background(Color.lavender, in: Capsule()) }.buttonStyle(.press).disabled(looking)
                }
            }
        }
    }

    private func find() {
        looking = true
        Task {
            let f = await nav.fuelAhead()
            withAnimation(.glide) { fuel = f; looking = false }
        }
    }

    private var tiles: some View {
        HStack(spacing: 10) {
            Tile(icon: nav.voice ? "speaker.wave.2.fill" : "speaker.slash.fill", text: nav.voice ? tr("Voice on") : tr("Voice off")) { nav.voice.toggle(); nav.objectWillChange.send() }
            Tile(icon: "plus.magnifyingglass", text: tr("Change destination")) { shell.show(.search, .large) }
            Tile(icon: "stop.fill", text: tr("End"), color: .red) { nav.stop() }
        }
    }
}

struct Tile: View {
    var icon: String
    var text: String
    var color = Color.ink
    var action: () -> Void
    var body: some View { Button { withAnimation(.glide) { action() } } label: { TileFace(icon: icon, text: text, color: color) }.buttonStyle(.press) }
}

struct TileFace: View {
    var icon: String
    var text: String
    var color = Color.ink
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title3.weight(.semibold)).frame(height: 24).contentTransition(.symbolEffect(.replace))
            Text(text).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
        }
        .foregroundStyle(color).frame(maxWidth: .infinity, minHeight: 84).padding(.horizontal, 4).surface(20)
    }
}

struct StylePicker: View {
    @EnvironmentObject private var nav: Navigator
    var body: some View {
        Picker(tr("Route type"), selection: $nav.style) { ForEach(RouteStyle.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented)
            .onChange(of: nav.style) { nav.replan() }
    }
}
