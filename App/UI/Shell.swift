// SPDX-License-Identifier: AGPL-3.0-or-later
import MapKit
import SwiftUI

/// What is currently visible: the map in the background and the content of the pull-up card in front.
@MainActor
final class Shell: ObservableObject {
    enum Tab: Int, CaseIterable, Identifiable {
        case ride, music, pass
        var id: Int { rawValue }
        var title: String { [tr("Ride"), tr("Music"), tr("Passport")][rawValue] }
        /// "Ride" uses our own motorcycle symbol.
        var icon: String { ["", "music.note", "person.text.rectangle.fill"][rawValue] }
    }
    enum Screen: Hashable {
        case home, search, place, route, ride(Date)
        /// Comparison of route types, without a place for a round trip.
        case plan(Place?)
    }

    static let low = PresentationDetent.height(92), mid = PresentationDetent.fraction(0.52)

    @Published var tab = Tab.ride
    @Published private(set) var screen = Screen.home
    @Published var detent = Shell.mid
    @Published var settings = false

    @Published var look = MapLook.standard
    @Published var following = false
    @Published var hits: [MKMapItem] = []
    @Published var selected: MKMapItem?
    @Published var focus = 0
    @Published var busy = false
    @Published var problem: String?
    var region: MKCoordinateRegion?

    /// Ride currently shown on the map.
    @Published var track: [RidePoint] = []
    @Published var scrub: Coord?

    func show(_ s: Screen, _ d: PresentationDetent? = nil) {
        withAnimation(.glide) {
            screen = s
            if let d { detent = d } else if detent == Self.low { detent = Self.mid }
            if case .ride = s {} else { track = []; scrub = nil }
        }
    }

    func home() {
        hits = []
        selected = nil
        problem = nil
        show(.home, Self.mid)
    }

    func open(_ t: Tab) {
        withAnimation(.glide) { tab = t; if t == .pass { detent = .large } else if tab != t || detent == Self.low { detent = Self.mid } }
    }

    // MARK: Search

    func search(_ r: MKLocalSearch.Request) {
        // Without a map region Apple guesses the place from the internet address, so prefer our own position.
        if let region { r.region = region } else if let c = DashHub.shared.current.fix?.coord {
            r.region = MKCoordinateRegion(center: .init(latitude: c.lat, longitude: c.lon), latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        }
        busy = true
        problem = nil
        selected = nil
        hits = []
        show(.place, Self.mid)
        Task {
            defer { busy = false }
            guard let found = try? await MKLocalSearch(request: r).start().mapItems, !found.isEmpty else {
                problem = tr("Nothing found. Please check the spelling and the internet connection.")
                return
            }
            withAnimation(.glide) {
                hits = found
                selected = found.count == 1 ? found[0] : nil
                focus += 1
            }
        }
    }

    func fuel() {
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = tr("Fuel station")
        r.pointOfInterestFilter = MKPointOfInterestFilter(including: [.gasStation])
        search(r)
    }

    func show(_ p: Place) {
        let i = MKMapItem(placemark: MKPlacemark(coordinate: .init(latitude: p.coord.lat, longitude: p.coord.lon)))
        i.name = p.name
        hits = []
        selected = i
        focus += 1
        show(.place, Self.mid)
    }
}

extension Place {
    init(_ i: MKMapItem) {
        let c = i.placemark.coordinate
        var text = ""
        if let a = i.placemark.postalAddress {
            text = [a.street, [a.postalCode, a.city].filter { !$0.isEmpty }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        self.init(name: i.name ?? tr("Destination"), detail: text, coord: Coord(lat: c.latitude, lon: c.longitude))
    }
}
