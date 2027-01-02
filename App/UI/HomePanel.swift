// SPDX-License-Identifier: AGPL-3.0-or-later
import MapKit
import ReplayKit
import SwiftUI

/// Start page: connection, current route, picture on the display and the latest rides.
struct HomePanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var model: DashModel
    @EnvironmentObject private var nav: Navigator
    @EnvironmentObject private var spotify: Spotify
    @EnvironmentObject private var rides: RideStore
    @State private var scanning = false
    @Environment(\.dynamicTypeSize) private var type
    var space: Namespace.ID

    var body: some View {
        Pane(bar: true) {
            if nav.phase != .idle { RouteCard(space: space) }
            if Signature.warns(Signature.end), let end = Signature.end { expiry(end) }
            connection
            display
            if spotify.track != nil { MusicBar() }
            if let p = model.parked, model.state != .connected { parked(p) }
            if !rides.rides.isEmpty {
                Heading(tr("Latest rides"))
                ForEach(rides.rides.prefix(3)) { r in RideCard(ride: r, space: space) }
                if rides.rides.count > 3 {
                    Button { shell.open(.pass) } label: { Text(tr("All \(rides.rides.count) rides")).font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 50).surface(25) }.buttonStyle(.press)
                }
            }
            cast
        }
        .sheet(isPresented: $scanning) { ScanSheet() }
    }

    /// With a free Apple ID iOS no longer opens the app after this time.
    private func expiry(_ end: Date) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "hourglass").font(.headline).foregroundStyle(.white).frame(width: 40, height: 40).background(.orange, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("CFDash has to be installed again soon")).font(.headline).foregroundStyle(Color.ink)
                    Text(tr("The signature ends \(end.formatted(.dateTime.weekday(.wide).hour().minute().locale(Language.shared.locale))). After that the app does not open until it is renewed or installed again from your computer. Your rides stay.")).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Connection

    private var connection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.symbol).foregroundStyle(model.color).symbolEffect(.variableColor.iterative, isActive: model.state == .waiting).accessibilityHidden(true)
                Text(model.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                Spacer()
                if model.state == .waiting || model.state == .connected {
                    Button(tr("Disconnect")) { withAnimation(.glide) { model.disconnect() } }.font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 16).frame(minHeight: 46)
            .background(Color.lavender, in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22, style: .continuous))
            VStack(alignment: .leading, spacing: 12) {
                Text(model.bike == nil && model.state == .off ? tr("Set up your bike") : model.bikeName).font(.title2.weight(.heavy)).foregroundStyle(Color.ink)
                if model.bike == nil, model.state == .off {
                    Text(tr("Open the page with the QR code on the bike and scan it once.")).font(.subheadline).foregroundStyle(.secondary)
                    Button { scanning = true } label: { Label(tr("Scan QR code"), systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity) }.buttonStyle(.main)
                } else if model.state == .waiting {
                    Text(tr("Switch the ignition on and open the page with the QR code on the display. The iPhone may stay locked.")).font(.subheadline).foregroundStyle(.secondary)
                } else if model.state == .off {
                    Button { withAnimation(.glide) { model.connect() } } label: { Text(tr("Connect")).frame(maxWidth: .infinity) }.buttonStyle(.main)
                } else {
                    let t = rides.trip
                    HStack {
                        Stat(value: Format.distance(max(20, t.meters)).value, unit: Format.distance(max(20, t.meters)).unit, label: tr("This ride"))
                        Stat(value: "\(Units.speed(t.average))", unit: Units.speed, label: tr("Average"))
                        Stat(value: "\(Int(max(t.leanLeft, t.leanRight).rounded()))°", label: tr("Lean angle"))
                    }
                    .animation(.glide, value: Int(t.meters / 100))
                }
                if model.permission == .denied || model.permission == .restricted {
                    Link(tr("Allow location access, otherwise the picture stops when the iPhone locks"), destination: URL(string: UIApplication.openSettingsURLString)!)
                        .font(.subheadline).foregroundStyle(.red)
                }
            }
            .padding(16)
        }
        .surface()
    }

    // MARK: Picture on the display

    /// Two columns at very large text sizes so every name can be read in full.
    private var display: some View {
        Card(padding: 12) {
            VStack(spacing: 10) {
                Preview()
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: type.isAccessibilitySize ? 2 : 4), spacing: 6) {
                    ForEach(Page.allCases) { p in
                        let on = model.page == p
                        Button { withAnimation(.glide) { model.page = p } } label: {
                            VStack(spacing: 5) {
                                Image(systemName: p.icon).font(.system(size: 18, weight: .semibold))
                                Text(p.short).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .foregroundStyle(on ? Color.onInk : Color.ink)
                            .background { if on { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.ink).matchedGeometryEffect(id: "page", in: space) } }
                        }
                        .buttonStyle(.press)
                        .accessibilityLabel(p.title)
                        .accessibilityInputLabels([p.short, p.title])
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: model.page)
    }

    /// Shows the walking route to the parked bike in Apple Maps.
    private func parked(_ p: Parked) -> some View {
        Button {
            let i = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: p.coord.lat, longitude: p.coord.lon)))
            i.name = tr("Motorcycle")
            i.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
        } label: {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "parkingsign").font(.headline).foregroundStyle(.white).frame(width: 40, height: 40).background(.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Bike parked")).font(.headline).foregroundStyle(Color.ink)
                        Text(p.time.formatted(.relative(presentation: .named).locale(Language.shared.locale))).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "figure.walk").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.press)
        .accessibilityHint(tr("Opens the walking route in Apple Maps"))
    }

    private var cast: some View {
        Card {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("Mirror screen")).font(.headline).foregroundStyle(Color.ink)
                    Text(model.state == .casting ? tr("Running. Tap to stop.") : tr("Shows any app on the display, such as Google Maps or YouTube. The iPhone has to stay unlocked, ideally in landscape."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                CastButton().frame(width: 56, height: 56).background(Color.brand, in: Circle())
            }
        }
    }
}

/// The current route as a travel card: departure, arrival and where you are.
struct RouteCard: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var nav: Navigator
    var space: Namespace.ID

    var body: some View {
        switch nav.phase {
        case .loading(let t):
            Card { HStack(spacing: 12) { ProgressView(); Text(t).font(.headline).foregroundStyle(Color.ink) } }
        case .failed(let t):
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(t).font(.subheadline)
                    Spacer()
                    Button("OK") { withAnimation(.glide) { nav.stop() } }.font(.headline).frame(minWidth: 44, minHeight: 44)
                }
            }
        default:
            Button { shell.show(.route, Shell.mid) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(nav.live.map { tr("Arrival in \(Format.duration($0.secondsLeft))") } ?? tr("Route")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                        Spacer()
                        if let l = nav.live {
                            HStack(spacing: 6) { BikeIcon(width: 26); Text(Format.distanceText(l.remaining)) }.font(.footnote.weight(.bold)).foregroundStyle(Color.brand)
                                .padding(.horizontal, 10).padding(.vertical, 5).background(Color.surface, in: Capsule())
                        }
                    }
                    .padding(.horizontal, 16).frame(minHeight: 46).background(LinearGradient(colors: [.lavender, .sky], startPoint: .leading, endPoint: .trailing))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(tr("To \(nav.destination)")).font(.title2.weight(.heavy)).foregroundStyle(Color.ink).lineLimit(2).multilineTextAlignment(.leading)
                        if let l = nav.live {
                            RouteTimes(start: nav.started, end: l.arrival, share: l.share)
                            if let t = l.turn {
                                HStack(spacing: 8) {
                                    Image(systemName: t.icon).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.onBrand).frame(width: 28, height: 28).background(Color.brand, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    Text(l.offRoute ? tr("Off route") : tr("In \(Format.distanceText(l.distance)): \(l.street)")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .background { RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.surface).matchedGeometryEffect(id: "route", in: space) }
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.hairline, lineWidth: 1))
            }
            .buttonStyle(.press)
            .accessibilityHint(tr("Opens the route"))
        }
    }
}

struct RouteTimes: View {
    var start: Date
    var end: Date
    var share: Double
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { time(start); WayLine(share: share).frame(minWidth: 50); time(end) }
            VStack(spacing: 6) { HStack { time(start); Spacer(); time(end) }; WayLine(share: share) }
            VStack(alignment: .leading, spacing: 6) { time(start); WayLine(share: share); time(end) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Departure \(start.formatted(date: .omitted, time: .shortened)), arrival \(end.formatted(date: .omitted, time: .shortened))"))
    }
    private func time(_ d: Date) -> some View {
        Text(d.formatted(date: .omitted, time: .shortened)).font(.system(.title2, design: .rounded).weight(.heavy)).monospacedDigit().foregroundStyle(Color.ink).contentTransition(.numericText()).lineLimit(1).fixedSize()
    }
}

/// A stored ride.
struct RideCard: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var rides: RideStore
    var ride: Ride
    var space: Namespace.ID
    @State private var line: [Coord] = []

    var body: some View {
        Button { shell.show(.ride(ride.id), Shell.mid) } label: {
            HStack(spacing: 14) {
                TrackShape(lines: [line]).stroke(Color.brand, style: .init(lineWidth: 3, lineCap: .round, lineJoin: .round)).padding(9)
                    .frame(width: 64, height: 64).background(Color.lavender, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .matchedGeometryEffect(id: ride.id, in: space).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(ride.name).font(.headline).foregroundStyle(Color.ink).lineLimit(2).multilineTextAlignment(.leading)
                    Text(ride.trip.start.formatted(.dateTime.weekday().day().month().hour().minute().locale(Language.shared.locale))).font(.subheadline).foregroundStyle(.secondary)
                    Text("\(Format.distanceText(ride.trip.meters)) · \(Format.duration(ride.trip.moving))").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(12).surface()
        }
        .buttonStyle(.press)
        .contextMenu { Button(role: .destructive) { withAnimation(.glide) { rides.delete(ride) } } label: { Label(tr("Delete"), systemImage: "trash") } }
        .task(id: ride.end) { line = await rides.lines([ride]).first ?? [] }
    }
}

/// Rides as lines, fitted into the area. As a shape the drawing can be animated.
struct TrackShape: Shape {
    var lines: [[Coord]]
    func path(in r: CGRect) -> Path {
        guard let f = TrackFit(lines, in: r) else { return Path() }
        return Path { p in for l in lines where l.count > 1 { p.addLines(l.map(f.point)) } }
    }
}

/// Position and scale at which lines fill a rectangle. The map behind the rides uses the same.
struct TrackFit {
    /// Points per world unit.
    var k: Double
    var x: Double, y: Double

    init?(_ lines: [[Coord]], in r: CGRect) {
        let w = lines.flatMap { $0 }.map(Geo.world)
        guard let x0 = w.map(\.x).min(), let x1 = w.map(\.x).max(), let y0 = w.map(\.y).min(), let y1 = w.map(\.y).max(), r.width > 0, r.height > 0 else { return nil }
        k = min(r.width / max(2e-5, x1 - x0), r.height / max(2e-5, y1 - y0))
        x = r.midX - (x0 + x1) / 2 * k
        y = r.midY - (y0 + y1) / 2 * k
    }

    func point(_ w: World) -> CGPoint { CGPoint(x: x + w.x * k, y: y + w.y * k) }
    func point(_ c: Coord) -> CGPoint { point(Geo.world(c)) }
    func world(_ p: CGPoint) -> World { World(x: (p.x - x) / k, y: (p.y - y) / k) }
}

/// The broadcast button of iOS. Only this button may start screen recording.
struct CastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        let cast = Bundle.main.builtInPlugInsURL.flatMap { Bundle(url: $0.appendingPathComponent("CFDashCast.appex")) }
        v.preferredExtension = cast?.bundleIdentifier ?? (Bundle.main.bundleIdentifier ?? "") + ".cast"
        v.showsMicrophoneButton = false
        for case let b as UIButton in v.subviews {
            b.setImage(UIImage(systemName: "rectangle.on.rectangle.angled", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))?.withTintColor(.onBrand, renderingMode: .alwaysOriginal), for: .normal)
            b.frame = v.bounds
            b.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            b.accessibilityLabel = tr("Mirror screen")
        }
        return v
    }
    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {}
}
