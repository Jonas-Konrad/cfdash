// SPDX-License-Identifier: AGPL-3.0-or-later
import Contacts
import MapKit
import SwiftUI

/// Apple's map with tappable places, search hits and the suggested routes.
struct AppleMap: UIViewRepresentable {
    var hits: [MKMapItem]
    @Binding var selected: MKMapItem?
    var routes: [Route]
    var chosen: Int
    /// When this value changes, the map brings everything important into view.
    var focus: Int
    var style = MapLook.standard
    /// Line of a stored ride and the point being looked at.
    var track: [RidePoint] = []
    var scrub: Coord?
    var live: Navigator.Live?
    var parked: Coord?
    @Binding var following: Bool
    /// Height of the card that covers the lower part of the map.
    var inset: CGFloat = 0
    var onRoute: (Int) -> Void
    var onRegion: (MKCoordinateRegion) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.showsUserLocation = true
        m.showsCompass = false
        m.pitchButtonVisibility = .hidden
        m.selectableMapFeatures = [.pointsOfInterest, .physicalFeatures]
        if let c = DashHub.shared.current.fix?.coord {
            m.setRegion(MKCoordinateRegion(center: .init(latitude: c.lat, longitude: c.lon), latitudinalMeters: 8000, longitudinalMeters: 8000), animated: false)
        } else {
            m.setUserTrackingMode(.follow, animated: false)
        }
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pressed))
        m.addGestureRecognizer(press)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        m.addGestureRecognizer(tap)
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if m.layoutMargins.bottom != inset { m.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: inset, right: 0) }
        c.syncStyle(m)
        c.syncPins(m)
        c.syncRoutes(m)
        c.syncLive(m)
        c.syncTrack(m)
        c.syncFollow(m)
        if c.focus != focus { c.focus = focus; c.fit(m) }
    }

    final class Pin: NSObject, MKAnnotation {
        let item: MKMapItem
        var coordinate: CLLocationCoordinate2D { item.placemark.coordinate }
        var title: String? { item.name }
        init(_ i: MKMapItem) { item = i }
    }

    final class Line: MKPolyline { var index = 0 }
    /// The part of the route already ridden.
    final class Done: MKPolyline {}
    final class Track: MKPolyline { var colors: [UIColor] = []; var stops: [CGFloat] = [] }

    /// Moving dots: the bike on the route, the inspected point of a ride, the parking spot.
    final class Dot: NSObject, MKAnnotation {
        enum Kind { case live, scrub, parked, start, end }
        let kind: Kind
        @objc dynamic var coordinate: CLLocationCoordinate2D
        init(_ k: Kind, _ c: Coord) { kind = k; coordinate = .init(latitude: c.lat, longitude: c.lon) }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: AppleMap
        var focus = 0
        private var shownRoutes: [Route] = []
        private var shownChoice = -1
        private var lookup: Task<Void, Never>?

        private var shownStyle: MapLook?
        private var shownTrack: Date?
        private var shownDone = -1
        private var dots: [Dot.Kind: Dot] = [:]

        init(_ p: AppleMap) { parent = p }

        func syncStyle(_ m: MKMapView) {
            guard shownStyle != parent.style else { return }
            shownStyle = parent.style
            switch parent.style {
            case .standard: m.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: .default)
            case .satellite: m.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
            }
        }

        private func dot(_ m: MKMapView, _ k: Dot.Kind, _ c: Coord?, animated: Bool = false) {
            guard let c else {
                if let d = dots.removeValue(forKey: k) { m.removeAnnotation(d) }
                return
            }
            let to = CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)
            guard let d = dots[k] else {
                let d = Dot(k, c)
                dots[k] = d
                return m.addAnnotation(d)
            }
            guard d.coordinate.latitude != to.latitude || d.coordinate.longitude != to.longitude else { return }
            if animated, !UIAccessibility.isReduceMotionEnabled { UIView.animate(withDuration: 1, delay: 0, options: [.curveLinear, .beginFromCurrentState]) { d.coordinate = to } } else { d.coordinate = to }
        }

        func syncLive(_ m: MKMapView) {
            let l = parent.track.isEmpty ? parent.live : nil
            dot(m, .live, l?.coord, animated: true)
            if let l, let v = dots[.live].flatMap({ m.view(for: $0) }) as? LiveMarker { v.show(l, camera: m.camera.heading) }
            m.view(for: m.userLocation)?.isHidden = l != nil
            dot(m, .parked, parent.track.isEmpty && l == nil ? parent.parked : nil)
            // Grey part behind the bike, renewed at most every 60 m.
            let step = l.map { Int($0.done / 60) } ?? -1
            guard step != shownDone, parent.routes.indices.contains(parent.chosen) else { return }
            shownDone = step
            m.removeOverlays(m.overlays.filter { $0 is Done })
            guard let l, step > 0 else { return }
            let p = (parent.routes[parent.chosen].shape.prefix(l.segment + 1) + [l.coord]).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            m.addOverlay(Done(coordinates: p, count: p.count), level: .aboveRoads)
        }

        /// The blue dot sometimes appears after our own marker and must not show twice.
        func mapView(_ m: MKMapView, didAdd views: [MKAnnotationView]) {
            if dots[.live] != nil { views.first { $0.annotation is MKUserLocation }?.isHidden = true }
        }

        func syncTrack(_ m: MKMapView) {
            dot(m, .scrub, parent.scrub)
            let id = parent.track.first?.t
            guard id != shownTrack else { return }
            shownTrack = id
            m.removeOverlays(m.overlays.filter { $0 is Track })
            dot(m, .start, parent.track.first?.c)
            dot(m, .end, parent.track.last?.c)
            guard parent.track.count > 1 else { return fit(m) }
            let p = parent.track.map { CLLocationCoordinate2D(latitude: $0.c.lat, longitude: $0.c.lon) }
            let t = Track(coordinates: p, count: p.count), step = max(1, p.count / 200)
            for i in stride(from: 0, to: p.count, by: step) {
                t.colors.append(Lean.color(parent.track[i].l.map(abs)))
                t.stops.append(t.location(atPointIndex: i))
            }
            m.addOverlay(t, level: .aboveRoads)
            fit(m)
        }

        func syncFollow(_ m: MKMapView) {
            if parent.following, let l = parent.live, parent.track.isEmpty {
                if m.userTrackingMode != .none { m.setUserTrackingMode(.none, animated: false) }
                let c = CLLocationCoordinate2D(latitude: l.coord.lat, longitude: l.coord.lon)
                m.setCamera(MKMapCamera(lookingAtCenter: c, fromDistance: 1800, pitch: 45, heading: l.heading), animated: true)
            } else if parent.following, m.userTrackingMode == .none {
                m.setUserTrackingMode(.follow, animated: true)
            } else if !parent.following, m.userTrackingMode != .none {
                m.setUserTrackingMode(.none, animated: true)
            }
        }

        /// Moving the map by hand ends follow mode.
        func mapView(_ m: MKMapView, regionWillChangeAnimated: Bool) {
            let touched = m.subviews.first?.gestureRecognizers?.contains { $0.state == .began || $0.state == .ended } ?? false
            if touched, parent.following { Task { parent.following = false } }
        }

        func syncPins(_ m: MKMapView) {
            var want = parent.hits
            if let s = parent.selected, !want.contains(s) { want.append(s) }
            let old = m.annotations.compactMap { $0 as? Pin }
            m.removeAnnotations(old.filter { !want.contains($0.item) })
            let have = Set(old.map(\.item))
            m.addAnnotations(want.filter { !have.contains($0) }.map(Pin.init))
            guard let s = parent.selected else {
                for a in m.selectedAnnotations where a is Pin { m.deselectAnnotation(a, animated: true) }
                return
            }
            // Apple itself marks a place that was tapped on the map.
            if !m.selectedAnnotations.contains(where: { ($0 as? Pin)?.item == s || $0 is MKMapFeatureAnnotation }),
               let pin = m.annotations.first(where: { ($0 as? Pin)?.item == s }) { m.selectAnnotation(pin, animated: true) }
        }

        func syncRoutes(_ m: MKMapView) {
            guard shownRoutes.map(\.length) != parent.routes.map(\.length) || shownChoice != parent.chosen else { return }
            let fresh = shownRoutes.map(\.length) != parent.routes.map(\.length)
            shownRoutes = parent.routes
            shownChoice = parent.chosen
            shownDone = -1
            m.removeOverlays(m.overlays.filter { !($0 is Track) })
            for (i, r) in parent.routes.enumerated().sorted(by: { a, _ in a.offset != parent.chosen }) {
                let p = r.shape.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                let l = Line(coordinates: p, count: p.count)
                l.index = i
                m.addOverlay(l, level: .aboveRoads)
            }
            if fresh, !parent.routes.isEmpty { fit(m) }
        }

        func fit(_ m: MKMapView) {
            // Searched places come first, otherwise the whole route.
            let items = parent.selected.map { [$0] } ?? parent.hits
            let shown = m.overlays.filter { parent.track.isEmpty ? !($0 is Track) : $0 is Track }
            var r = items.isEmpty ? shown.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) } : .null
            if !items.isEmpty {
                for i in items { r = r.union(MKMapRect(origin: MKMapPoint(i.placemark.coordinate), size: MKMapSize(width: 1, height: 1))) }
                guard !r.isNull else { return }
                let least = 1200 * MKMapPointsPerMeterAtLatitude(items[0].placemark.coordinate.latitude)
                if r.width < least, r.height < least { r = r.insetBy(dx: (r.width - least) / 2, dy: (r.height - least) / 2) }
            }
            guard !r.isNull else { return }
            m.setVisibleMapRect(r, edgePadding: UIEdgeInsets(top: 90, left: 40, bottom: 40, right: 96), animated: true)
        }

        func mapView(_ m: MKMapView, rendererFor o: MKOverlay) -> MKOverlayRenderer {
            if let t = o as? Track {
                let r = MKGradientPolylineRenderer(polyline: t)
                r.setColors(t.colors, locations: t.stops)
                r.lineWidth = 6; r.lineCap = .round; r.lineJoin = .round
                return r
            }
            if let d = o as? Done {
                let r = MKPolylineRenderer(polyline: d)
                r.strokeColor = .systemGray2; r.lineWidth = 7; r.lineCap = .round
                return r
            }
            guard let l = o as? Line else { return MKOverlayRenderer(overlay: o) }
            let r = MKPolylineRenderer(polyline: l), on = l.index == parent.chosen
            r.strokeColor = on ? .systemBlue : .systemGray
            r.lineWidth = on ? 7 : 5
            r.lineCap = .round; r.lineJoin = .round
            r.alpha = on ? 1 : 0.65
            return r
        }

        func mapView(_ m: MKMapView, viewFor a: MKAnnotation) -> MKAnnotationView? {
            if let d = a as? Dot {
                let v: MKAnnotationView
                if d.kind == .live { v = LiveMarker(annotation: d, reuseIdentifier: nil) } else {
                    v = MKAnnotationView(annotation: d, reuseIdentifier: nil)
                    v.image = Self.badge(d.kind)
                }
                v.displayPriority = .required
                v.zPriority = d.kind == .live || d.kind == .scrub ? .max : .defaultUnselected
                v.isEnabled = false
                return v
            }
            guard let p = a as? Pin else { return nil }
            let v = m.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView ?? MKMarkerAnnotationView(annotation: p, reuseIdentifier: "pin")
            v.annotation = p
            v.displayPriority = .required
            v.glyphImage = UIImage(systemName: p.item.pointOfInterestCategory == .gasStation ? "fuelpump.fill" : "mappin")
            v.markerTintColor = .systemRed
            return v
        }

        func mapView(_ m: MKMapView, didSelect a: MKAnnotation) {
            if let p = a as? Pin { if parent.selected != p.item { parent.selected = p.item }; return }
            guard let f = a as? MKMapFeatureAnnotation else { return }
            lookup?.cancel()
            lookup = Task {
                guard let item = try? await MKMapItemRequest(mapFeatureAnnotation: f).mapItem, !Task.isCancelled else { return }
                parent.selected = item
            }
        }

        func mapView(_ m: MKMapView, didDeselect a: MKAnnotation) {
            guard a is MKMapFeatureAnnotation || (a as? Pin)?.item == parent.selected else { return }
            // When switching to another place, the new selection follows immediately.
            Task { if m.selectedAnnotations.isEmpty, parent.selected != nil { parent.selected = nil } }
        }

        func mapView(_ m: MKMapView, regionDidChangeAnimated: Bool) { parent.onRegion(m.region) }

        static func badge(_ k: Dot.Kind) -> UIImage {
            let big = k == .scrub || k == .parked, d: CGFloat = big ? 34 : 20
            return UIGraphicsImageRenderer(size: CGSize(width: d + 8, height: d + 8)).image { c in
                let r = CGRect(x: 4, y: 4, width: d, height: d)
                c.cgContext.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: UIColor.black.withAlphaComponent(0.35).cgColor)
                UIColor.white.setFill()
                c.cgContext.fillEllipse(in: r)
                c.cgContext.setShadow(offset: .zero, blur: 0)
                (k == .start ? UIColor.systemGreen : k == .end ? UIColor.systemRed : k == .parked ? UIColor.systemBlue : UIColor.label.resolvedColor(with: .init(userInterfaceStyle: .light))).setFill()
                c.cgContext.fillEllipse(in: r.insetBy(dx: 3, dy: 3))
                if k == .parked, let i = UIImage(systemName: "parkingsign", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    i.draw(at: CGPoint(x: r.midX - i.size.width / 2, y: r.midY - i.size.height / 2))
                } else if k == .scrub {
                    UIImage(named: "Motorcycle")?.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: CGRect(x: r.midX - 12, y: r.midY - 6.8, width: 24, height: 13.7))
                }
            }
        }

        /// Press and hold drops a pin anywhere.
        @objc func pressed(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began, let m = g.view as? MKMapView else { return }
            let c = m.convert(g.location(in: m), toCoordinateFrom: m)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            lookup?.cancel()
            lookup = Task {
                let mark = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first
                guard !Task.isCancelled else { return }
                let item = MKMapItem(placemark: mark.map { MKPlacemark(coordinate: c, postalAddress: $0.postalAddress ?? CNPostalAddress()) } ?? MKPlacemark(coordinate: c))
                item.name = mark?.name ?? tr("Dropped pin")
                parent.selected = item
            }
        }

        /// Tapping a grey route selects it.
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let m = g.view as? MKMapView, parent.routes.count > 1 else { return }
            let at = g.location(in: m)
            var best = (CGFloat(24), -1)
            for (i, r) in parent.routes.enumerated() where i != parent.chosen {
                for c in r.shape {
                    let p = m.convert(CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon), toPointTo: m)
                    let d = hypot(p.x - at.x, p.y - at.y)
                    if d < best.0 { best = (d, i) }
                }
            }
            if best.1 >= 0 { parent.onRoute(best.1) }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { true }
    }
}

enum MapLook { case standard, satellite }

/// The bike on the route: blue arrow with a bubble showing the next instruction.
final class LiveMarker: MKAnnotationView {
    private let arrow = UIImageView()
    private let bubble = UIView()
    private let label = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        let disc = UIView(frame: CGRect(x: 6, y: 6, width: 32, height: 32))
        disc.backgroundColor = .systemBlue
        disc.layer.cornerRadius = 16
        disc.layer.borderWidth = 3
        disc.layer.borderColor = UIColor.white.cgColor
        disc.layer.shadowOpacity = 0.3
        disc.layer.shadowRadius = 5
        disc.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(disc)
        arrow.image = UIImage(systemName: "location.north.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        arrow.tintColor = .white
        arrow.contentMode = .center
        arrow.frame = disc.frame
        addSubview(arrow)
        bubble.backgroundColor = UIColor(red: 0.06, green: 0.10, blue: 0.16, alpha: 0.94)
        bubble.layer.cornerRadius = 14
        bubble.layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        bubble.addSubview(label)
        addSubview(bubble)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ l: Navigator.Live, camera: Double) {
        arrow.transform = CGAffineTransform(rotationAngle: (l.heading - camera) * .pi / 180)
        label.text = l.offRoute ? tr("Off route") : l.street.isEmpty ? Format.distanceText(l.distance) : "\(Format.distanceText(l.distance)) · \(l.street)"
        let s = label.sizeThatFits(CGSize(width: 220, height: 20)), w = min(220, s.width)
        label.frame = CGRect(x: 12, y: 6, width: w, height: s.height)
        bubble.frame = CGRect(x: 22 - (w + 24) / 2, y: -s.height - 14, width: w + 24, height: s.height + 12)
    }
}

/// Track colour by lean angle, from blue through yellow to red.
enum Lean {
    static func color(_ deg: Double?) -> UIColor {
        guard let deg else { return .systemBlue }
        let stops: [(Double, (CGFloat, CGFloat, CGFloat))] = [(0, (0.18, 0.44, 0.95)), (12, (0.10, 0.70, 0.72)), (22, (0.98, 0.76, 0.18)), (32, (0.98, 0.48, 0.16)), (42, (0.90, 0.20, 0.22))]
        guard let i = stops.firstIndex(where: { $0.0 >= deg }), i > 0 else { let c = deg <= 0 ? stops[0].1 : stops.last!.1; return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1) }
        let a = stops[i - 1], b = stops[i], t = CGFloat((deg - a.0) / (b.0 - a.0))
        return UIColor(red: a.1.0 + (b.1.0 - a.1.0) * t, green: a.1.1 + (b.1.1 - a.1.1) * t, blue: a.1.2 + (b.1.2 - a.1.2) * t, alpha: 1)
    }
}

/// Suggestions from Apple Maps while typing.
@MainActor
final class Suggestions: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var list: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
    }

    func update(_ text: String, near: MKCoordinateRegion?) {
        if let near { completer.region = near }
        if text.isEmpty { completer.cancel(); list = [] } else { completer.queryFragment = text }
    }

    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) { MainActor.assumeIsolated { list = completer.results } }
    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError error: Error) { MainActor.assumeIsolated { list = [] } }
}

/// Apple's place card with photos, opening hours and phone number.
@available(iOS 18.0, *)
struct PlaceDetail: UIViewControllerRepresentable {
    var item: MKMapItem
    var close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(close) }
    func makeUIViewController(context: Context) -> MKMapItemDetailViewController {
        let c = MKMapItemDetailViewController(mapItem: item)
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: MKMapItemDetailViewController, context: Context) {}

    final class Coordinator: NSObject, MKMapItemDetailViewControllerDelegate {
        let close: () -> Void
        init(_ c: @escaping () -> Void) { close = c }
        func mapItemDetailViewControllerDidFinish(_ c: MKMapItemDetailViewController) { close() }
    }
}
