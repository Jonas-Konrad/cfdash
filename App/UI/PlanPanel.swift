// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Before the ride: all route types side by side, to a destination or as a round trip.
struct PlanPanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var nav: Navigator
    /// nil = round trip.
    var place: Place?
    @AppStorage("loopLength") private var length = 120.0
    /// Direction in degrees, -1 = the best one.
    @AppStorage("loopHeading") private var heading = -1.0

    @State private var editing = true

    private var chosen: Navigator.Plan? { nav.plans.first { $0.style == nav.picked } }
    private var loop: Navigator.Wish { .loop(length: length * (Units.miles ? 1609.344 : 1000), heading: heading < 0 ? nil : heading) }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(over: place == nil ? tr("Starts and ends here") : tr("Compare routes"), title: place?.name ?? tr("Round trip")) {
                if let place { RoundButton(icon: "chevron.left", label: tr("Back")) { shell.show(place) } } else { RoundButton(icon: "chevron.left", label: tr("Back")) { shell.show(.search, .large) } }
                RoundButton(icon: "xmark", label: tr("Close")) { shell.home() }
            }
            Pane {
                if place == nil { if editing || nav.plans.isEmpty { wishes } else { summary } }
                if !nav.plans.isEmpty {
                    ForEach(nav.plans) { card($0) }
                    if nav.comparing {
                        HStack(spacing: 10) { ProgressView(); Text(tr("Looking for the best bends, this can take up to a minute.")) }
                            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    } else if nav.plans.allSatisfy(\.failed) {
                        Label(tr("No route possible. Please check the internet connection."), systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange)
                    }
                    Button { nav.startPlan(); shell.show(.route, Shell.mid) } label: {
                        HStack { Image(systemName: "arrow.triangle.turn.up.right.diamond.fill"); Text(tr("Send route to display")) }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.main).disabled(chosen?.route == nil)
                    Text(tr("The share of bends is an estimate from the shape of the road, the speed limit and the lean angle a bend needs. Towns do not count. Travel times are without traffic."))
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                }
            }
        }
        .task { if let place, nav.wish != .place(place) { nav.compare(.place(place)) } }
    }

    // MARK: Round trip

    private var wishes: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(tr("Length")).font(.headline)
                    Spacer()
                    Text("\(Int(length)) \(Units.long)").font(.system(.title2, design: .rounded).weight(.heavy)).contentTransition(.numericText())
                }
                .foregroundStyle(Color.ink)
                Slider(value: $length, in: 30...400, step: 10) { Text(tr("Length")) }.tint(.brand).accessibilityValue("\(Int(length)) \(Units.long)")
                Text(tr("Direction")).font(.headline).foregroundStyle(Color.ink)
                Chips {
                    ForEach([-1.0, 0, 45, 90, 135, 180, 225, 270, 315], id: \.self) { h in
                        Chip(icon: h < 0 ? "sparkles" : "location.north.fill", text: Self.name(h), on: heading == h, turn: max(0, h)) { heading = h }
                    }
                }
                .padding(.horizontal, -16)
                Button { withAnimation(.glide) { nav.compare(loop); editing = false; shell.detent = Shell.mid } } label: {
                    HStack { Image(systemName: "arrow.triangle.2.circlepath"); Text(tr("Suggest round trips")) }
                        .font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 48).background(Color.lavender, in: Capsule())
                }
                .buttonStyle(.press).disabled(nav.wish == loop && !nav.plans.allSatisfy(\.failed)).opacity(nav.wish == loop && !nav.plans.allSatisfy(\.failed) ? 0.5 : 1)
            }
        }
        .sensoryFeedback(.selection, trigger: heading)
    }

    /// The wishes in one row, so that the results have room next to the map.
    private var summary: some View {
        Button { withAnimation(.glide) { editing = true; shell.detent = .large } } label: {
            HStack {
                Text("\(Int(length)) \(Units.long) · \(Self.name(heading))").font(.headline).foregroundStyle(Color.ink)
                Spacer()
                Text(tr("Change")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.brand)
            }
            .padding(.horizontal, 16).frame(minHeight: 52).surface(20)
        }
        .buttonStyle(.press)
    }

    private static func name(_ h: Double) -> String {
        h < 0 ? tr("Best bends") : [tr("North"), tr("Northeast"), tr("East"), tr("Southeast"), tr("South"), tr("Southwest"), tr("West"), tr("Northwest")][Int(h / 45) % 8]
    }

    // MARK: Result

    private func card(_ p: Navigator.Plan) -> some View {
        let on = nav.picked == p.style
        return Button { withAnimation(.glide) { nav.picked = p.style } } label: {
            HStack(spacing: 12) {
                Image(systemName: p.style.icon).font(.headline).foregroundStyle(on ? Color.onBrand : Color.brand)
                    .frame(width: 44, height: 44).background(on ? Color.brand : Color.lavender, in: Circle())
                VStack(alignment: .leading, spacing: 6) {
                    Text(p.style.title).font(.headline).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                    if p.failed { Text(tr("Not found")).font(.subheadline).foregroundStyle(.secondary) } else {
                        HStack(spacing: 8) {
                            Capsule().fill(Color.ink.opacity(0.12)).frame(width: 84, height: 6)
                                // Half of the way in bends is already a mountain pass and fills the bar.
                                .overlay(alignment: .leading) { Capsule().fill(Color.brand).frame(width: 84 * min(1, (p.share ?? 0) * 2)) }
                            Text(p.share.map { tr("\(Int(($0 * 100).rounded())) % bends") } ?? " ").font(.footnote.weight(.medium)).foregroundStyle(.secondary).contentTransition(.numericText())
                        }
                    }
                }
                Spacer(minLength: 4)
                if let r = p.route {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Format.duration(r.duration)).font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(Color.ink)
                        Text(Format.distanceText(r.length)).font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if !p.failed { ProgressView() }
            }
            .padding(12)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(on ? Color.brand : Color.hairline, lineWidth: on ? 2.5 : 1))
        }
        .buttonStyle(.press)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.glide, value: p)
    }
}

/// Row of choices that scrolls sideways if it is too wide.
struct Chips<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView(.horizontal) { HStack(spacing: 8) { content }.padding(.horizontal, 16) }.scrollIndicators(.hidden)
    }
}

struct Chip: View {
    var icon: String
    var text: String
    var on: Bool
    var turn = 0.0
    var action: () -> Void
    var body: some View {
        Button { withAnimation(.glide) { action() } } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).rotationEffect(.degrees(turn)).accessibilityHidden(true)
                Text(text).lineLimit(1)
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(on ? Color.onInk : Color.ink)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(on ? Color.ink : Color.surface, in: Capsule())
            .overlay(Capsule().stroke(on ? .clear : Color.hairline, lineWidth: 1))
        }
        .buttonStyle(.press).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Route type for everything that is calculated without a comparison.
struct StylePicker: View {
    @EnvironmentObject private var nav: Navigator
    var body: some View {
        ScrollViewReader { s in
            Chips { ForEach(RouteStyle.allCases) { t in Chip(icon: t.icon, text: t.title, on: nav.style == t) { nav.setStyle(t) }.id(t) } }
                .padding(.horizontal, -16)
                .onAppear { s.scrollTo(nav.style, anchor: .center) }
        }
        .sensoryFeedback(.selection, trigger: nav.style)
        .accessibilityElement(children: .contain).accessibilityLabel(tr("Route type"))
    }
}
