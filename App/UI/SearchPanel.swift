// SPDX-License-Identifier: AGPL-3.0-or-later
import MapKit
import SwiftUI
import UniformTypeIdentifiers

/// Find a destination: suggestions from Apple Maps, home and recent destinations.
struct SearchPanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var nav: Navigator
    @StateObject private var suggestions = Suggestions()
    @State private var text = ""
    @FocusState private var typing: Bool
    @State private var choosing = false

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(over: tr("New route"), title: tr("Where to?")) { RoundButton(icon: "xmark", label: tr("Close")) { shell.home() } }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.headline).foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(tr("Place, address or link"), text: $text).font(.body.weight(.medium)).focused($typing).submitLabel(.search).autocorrectionDisabled().onSubmit(submit)
                if !text.isEmpty { Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44) }.accessibilityLabel(tr("Clear input")) }
            }
            .padding(.leading, 16).padding(.trailing, 6).frame(minHeight: 54).background(Color.surface, in: Capsule()).overlay(Capsule().stroke(Color.hairline, lineWidth: 1))
            .padding(.horizontal, 16).padding(.bottom, 8)
            Pane {
                if text.isEmpty { start } else {
                    ForEach(suggestions.list, id: \.self) { s in
                        Button { shell.search(MKLocalSearch.Request(completion: s)) } label: { row("mappin", s.title, s.subtitle, nil) }.buttonStyle(.press)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { r in
            if case .success(let url) = r { DashModel.shared.open(file: url) }
        }
        .onChange(of: text) { suggestions.update(text, near: shell.region) }
        .task {
            guard UserDefaults.standard.string(forKey: "page") == nil else { return }
            try? await Task.sleep(for: .milliseconds(450))
            typing = true
        }
    }

    @ViewBuilder private var start: some View {
        HStack(spacing: 10) {
            if let h = nav.home { Tile(icon: "house.fill", text: tr("Go home")) { nav.go(h) } }
            Tile(icon: "fuelpump.fill", text: tr("Fuel stations")) { shell.fuel() }
            Tile(icon: "mappin.and.ellipse", text: tr("Choose on the map")) { shell.show(.home, Shell.low) }
        }
        Heading(tr("Route type"))
        StylePicker()
        Heading(tr("Tours"))
        ForEach(nav.tours) { t in
            Button { nav.follow(t) } label: { row("point.topleft.down.to.point.bottomright.curvepath", t.name, "", Format.distanceText(max(20, t.length))) }
                .buttonStyle(.press)
                .contextMenu {
                    Button { nav.follow(t.reversed) } label: { Label(tr("Ride in the other direction"), systemImage: "arrow.uturn.backward") }
                    Button(role: .destructive) { withAnimation(.glide) { nav.remove(t) } } label: { Label(tr("Remove"), systemImage: "trash") }
                }
        }
        Button { shell.show(.plan(nil), .large) } label: { row("arrow.triangle.2.circlepath", tr("Round trip"), tr("Choose length, direction and type of route"), nil) }.buttonStyle(.press)
        Button { choosing = true } label: { row("square.and.arrow.down", tr("Import a GPX file"), tr("For example from Kurviger or calimoto"), nil) }.buttonStyle(.press)
        if case .loading(let t) = nav.phase { Card { HStack(spacing: 12) { ProgressView(); Text(t).font(.headline).foregroundStyle(Color.ink) } } }
        if case .failed(let t) = nav.phase { Label(t, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
        if !nav.recent.isEmpty {
            Heading(tr("Recent destinations"))
            ForEach(Array(nav.recent.enumerated()), id: \.element.id) { i, p in
                Button { shell.show(p) } label: { row(nav.home == p ? "house.fill" : "clock.arrow.circlepath", p.name, p.detail, nav.distance(to: p)) }
                    .buttonStyle(.press)
                    .contextMenu {
                        Button { nav.setHome(p) } label: { Label(tr("Save as home"), systemImage: "house") }
                        Button(role: .destructive) { withAnimation(.glide) { nav.forget([i]) } } label: { Label(tr("Remove"), systemImage: "trash") }
                    }
            }
        }
        Text(tr("You can also tap “Share” in Google Maps or Apple Maps and then choose CFDash.")).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }

    private func row(_ icon: String, _ title: String, _ detail: String, _ distance: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.subheadline.weight(.bold)).foregroundStyle(Color.brand).frame(width: 40, height: 40).background(Color.lavender, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading) }
            }
            Spacer(minLength: 4)
            if let distance { Text(distance).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.secondary) }
        }
        .padding(12).surface(20)
    }

    private func submit() {
        guard !text.isEmpty else { return }
        if MapLink.firstURL(in: text) != nil { nav.open(text); return }
        let r = MKLocalSearch.Request()
        r.naturalLanguageQuery = text
        shell.search(r)
    }
}

/// Selected place or the hits of a search.
struct PlacePanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var nav: Navigator
    @State private var detail = false

    var body: some View {
        VStack(spacing: 0) {
            if let s = shell.selected { chosen(s).id(s).transition(.morph) } else { list.transition(.morph) }
        }
        .animation(.glide, value: shell.selected)
        .sheet(isPresented: $detail) {
            if #available(iOS 18.0, *), let s = shell.selected { PlaceDetail(item: s) { detail = false }.presentationDetents([.medium, .large]) }
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            PaneHeader(over: tr("Search"), title: shell.busy ? tr("Searching …") : shell.hits.isEmpty ? tr("No results") : tr("\(shell.hits.count) results")) { RoundButton(icon: "xmark", label: tr("Close")) { shell.home() } }
            Pane {
                if shell.busy { ProgressView().padding(30) }
                if let p = shell.problem { Card { Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) } }
                ForEach(shell.hits.map { ($0, Place($0)) }.sorted { far($0.1) < far($1.1) }, id: \.0) { i, p in
                    Button { shell.selected = i } label: {
                        HStack(spacing: 12) {
                            Image(systemName: i.pointOfInterestCategory == .gasStation ? "fuelpump.fill" : "mappin").font(.subheadline.weight(.bold)).foregroundStyle(Color.brand).frame(width: 40, height: 40).background(Color.lavender, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                                if !p.detail.isEmpty { Text(p.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                            }
                            Spacer(minLength: 4)
                            if let d = nav.distance(to: p) { Text(d).font(.system(.subheadline, design: .rounded).weight(.semibold)).foregroundStyle(.secondary) }
                        }
                        .padding(12).surface(20)
                    }
                    .buttonStyle(.press)
                }
            }
        }
    }

    private func far(_ p: Place) -> Double { DashHub.shared.current.fix.map { Geo.distance($0.coord, p.coord) } ?? 0 }

    private func chosen(_ s: MKMapItem) -> some View {
        let p = Place(s)
        return VStack(spacing: 0) {
            PaneHeader(over: nav.distance(to: p).map { tr("\($0) as the crow flies") } ?? tr("Destination"), title: p.name) {
                if shell.hits.count > 1 { RoundButton(icon: "chevron.left", label: tr("Back to the results")) { shell.selected = nil } }
                RoundButton(icon: "xmark", label: tr("Close")) { shell.home() }
            }
            Pane {
                if !p.detail.isEmpty { Text(p.detail).font(.body).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4) }
                Button { shell.show(.plan(p), Shell.mid) } label: { HStack { Image(systemName: "arrow.triangle.branch"); Text(tr("Compare routes")) }.frame(maxWidth: .infinity) }.buttonStyle(.main)
                StylePicker()
                Button { nav.go(p) } label: {
                    HStack { if case .loading = nav.phase { ProgressView() } else { Image(systemName: "arrow.triangle.turn.up.right.diamond.fill") }; Text(tr("Send route to display")) }
                        .font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 48).background(Color.lavender, in: Capsule())
                }
                .buttonStyle(.press)
                if case .failed(let t) = nav.phase { Label(t, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
                HStack(spacing: 10) {
                    if nav.live != nil { Tile(icon: "plus", text: tr("Add as a stop")) { nav.addStop(p) } }
                    Tile(icon: nav.home == p ? "house.fill" : "house", text: nav.home == p ? tr("Is home") : tr("Set as home")) { nav.setHome(p) }
                    if #available(iOS 18.0, *) { Tile(icon: "info.circle", text: tr("Details")) { detail = true } }
                }
            }
        }
    }
}
