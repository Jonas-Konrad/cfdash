// SPDX-License-Identifier: AGPL-3.0-or-later
import Charts
import SwiftUI

/// A stored ride. Its line lies on the map behind, coloured by lean angle.
struct RidePanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var rides: RideStore
    @EnvironmentObject private var nav: Navigator
    @AppStorage("bendReport") private var wanted = false
    @State private var report: BendReport?
    let ride: Ride
    var space: Namespace.ID
    @State private var samples: [Sample] = []
    @State private var points: [RidePoint] = []
    @State private var kind = Kind.speed
    @State private var at: Double?
    @State private var file: URL?
    @State private var picture: URL?
    @State private var asking = false
    @State private var play: Task<Void, Never>?

    private struct Sample: Identifiable { var id: Int; var km: Double; var kmh: Double; var height: Double?; var lean: Double? }
    private enum Kind: String, CaseIterable, Identifiable {
        case speed, height, lean
        var title: String { self == .speed ? tr("Speed") : self == .height ? tr("Altitude") : tr("Lean angle") }
        var id: String { rawValue }
        var unit: String { self == .speed ? Units.speed : self == .height ? "m" : "°" }
    }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(over: ride.trip.start.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Language.shared.locale)), title: ride.name) {
                if let picture { ShareLink(item: picture) { RoundIcon(icon: "square.and.arrow.up") }.buttonStyle(.press).accessibilityLabel(tr("Share image of the ride")) }
                RoundButton(icon: "xmark", label: tr("Close")) { shell.home() }
            }
            Pane {
                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        RouteTimes(start: ride.trip.start, end: ride.end, share: at.map { $0 / max(0.1, samples.last?.km ?? 1) } ?? 1)
                        HStack {
                            Stat(value: Format.distance(ride.trip.meters).value, unit: Format.distance(ride.trip.meters).unit, label: tr("Distance"))
                            Stat(value: Format.duration(ride.trip.moving), label: tr("Riding time"))
                            Stat(value: "\(Units.speed(ride.trip.average))", unit: Units.speed, label: tr("Average"))
                        }
                    }
                }
                if samples.count > 2 { curve }
                if wanted, let report { BendCard(report: report) { i in play?.cancel(); play = nil; focus(i) } }
                LeanCard(left: ride.trip.leanLeft, right: ride.trip.leanRight)
                Card {
                    HStack {
                        Stat(value: "\(Units.speed(ride.trip.top))", unit: Units.speed, label: tr("Top speed"))
                        Stat(value: "\(Int(ride.trip.climb.rounded()))", unit: "m", label: tr("Climb"))
                        Stat(value: Format.duration(max(60, ride.end.timeIntervalSince(ride.trip.start) - ride.trip.moving)), label: tr("Breaks"))
                    }
                }
                if points.count > 10 {
                    Button { nav.follow(Tour(name: ride.name, line: GPX.thin(points.map(\.c)))) } label: {
                        HStack { if case .loading = nav.phase { ProgressView() } else { Image(systemName: "arrow.triangle.turn.up.right.diamond.fill") }; Text(tr("Ride this again")) }
                            .font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 50).surface(25)
                    }
                    .buttonStyle(.press)
                }
                HStack(spacing: 10) {
                    if let picture { ShareLink(item: picture) { TileFace(icon: "photo", text: tr("Share image")) }.buttonStyle(.press) }
                    if let file { ShareLink(item: file) { TileFace(icon: "point.bottomleft.forward.to.point.topright.scurvepath", text: tr("Share GPX")) }.buttonStyle(.press) }
                    Tile(icon: "trash", text: tr("Delete"), color: .red) { asking = true }
                }
            }
        }
        .confirmationDialog(tr("Delete this ride?"), isPresented: $asking, titleVisibility: .visible) {
            Button(tr("Delete"), role: .destructive) { shell.home(); rides.delete(ride) }
        } message: { Text(tr("The recording cannot be restored afterwards.")) }
        .task { await load() }
        .onDisappear { play?.cancel() }
    }

    // MARK: Chart

    private var curve: some View {
        let now = at.flatMap { a in samples.min { abs($0.km - a) < abs($1.km - a) } }
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(now.map { value($0).map { "\(Int($0.rounded()))" } ?? "–" } ?? kind.title).font(.system(.title2, design: .rounded).weight(.heavy)).foregroundStyle(Color.ink)
                        Text(now.map { tr("\(kind.unit) at \(Format.decimal($0.km)) \(Units.long)") } ?? tr("Move your finger along the curve")).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    RoundButton(icon: play == nil ? "play.fill" : "stop.fill", label: play == nil ? tr("Play ride") : tr("Stop"), filled: true) { replay() }
                }
                Picker(tr("Chart"), selection: $kind) {
                    ForEach(Kind.allCases.filter { k in k == .speed || samples.contains { k == .height ? $0.height != nil : $0.lean != nil } }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Chart {
                    ForEach(samples.filter { value($0) != nil }) { s in
                        LineMark(x: .value("km", s.km), y: .value(kind.title, value(s) ?? 0)).foregroundStyle(Color.brand).lineStyle(.init(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                    if kind == .lean { RuleMark(y: .value(tr("Straight"), 0)).foregroundStyle(Color.ink.opacity(0.25)).lineStyle(.init(lineWidth: 1)) }
                    if let now {
                        RuleMark(x: .value("km", now.km)).foregroundStyle(Color.ink.opacity(0.35))
                        PointMark(x: .value("km", now.km), y: .value(kind.title, value(now) ?? 0)).foregroundStyle(Color.ink).symbolSize(110)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: kind != .height))
                .chartXScale(domain: 0...max(0.1, samples.last?.km ?? 1))
                .chartXSelection(value: Binding(get: { at }, set: { v in if let v { play?.cancel(); play = nil; move(v) } }))
                .frame(height: 170)
                .animation(.glide, value: kind)
                .accessibilityLabel(tr("\(kind.title) along the route"))
                if kind == .lean { Text(tr("Right turns above, left turns below")).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .sensoryFeedback(.selection, trigger: kind)
    }

    private func value(_ s: Sample) -> Double? { kind == .speed ? s.kmh : kind == .height ? s.height : s.lean }

    /// The point on the map follows the finger.
    private func move(_ km: Double) {
        at = km
        if let s = samples.min(by: { abs($0.km - km) < abs($1.km - km) }), points.indices.contains(s.id) { shell.scrub = points[s.id].c }
    }

    /// Shows a bend of the report on the map and in the chart.
    private func focus(_ i: BendReport.Item) {
        guard points.indices.contains(i.point) else { return }
        kind = .lean
        at = samples.min { abs($0.id - i.point) < abs($1.id - i.point) }?.km
        shell.scrub = points[i.point].c
    }

    /// Plays the whole ride in about 14 seconds.
    private func replay() {
        if let p = play { p.cancel(); play = nil; return }
        guard let end = samples.last?.km else { return }
        let from = at.map { $0 < end * 0.98 ? $0 : 0 } ?? 0
        play = Task {
            let steps = 280
            for i in 0...steps where Double(i) / Double(steps) * end >= from {
                guard !Task.isCancelled else { return }
                move(end * Double(i) / Double(steps))
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { play = nil }
        }
    }

    private func load() async {
        points = rides.points(ride)
        var meters = 0.0, all: [Sample] = []
        for (i, p) in points.enumerated() {
            if i > 0 { meters += Geo.distance(points[i - 1].c, p.c) }
            all.append(Sample(id: i, km: Units.long(meters), kmh: p.v * (Units.miles ? 3600 / Units.mile : 3.6), height: p.h, lean: p.l))
        }
        // At most 300 points, the chart shows no more than that.
        let step = max(1, all.count / 300)
        samples = all.filter { $0.id % step == 0 }
        shell.track = points
        if wanted { let p = points; report = await Task.detached { BendReport(p) }.value }
        file = rides.gpx(ride)
        let line = await rides.lines([ride])
        picture = SharePoster.make(name: tr("Ride"), lines: line, over: ride.trip.start.formatted(.dateTime.day().month(.wide).year().locale(Language.shared.locale)), title: ride.name,
                                   stats: [(Format.distanceText(ride.trip.meters), tr("Distance")), (Format.duration(ride.trip.moving), tr("Riding time")), ("\(Int(max(ride.trip.leanLeft, ride.trip.leanRight).rounded()))°", tr("Lean angle")), ("\(Int(ride.trip.climb.rounded())) m", tr("Climb"))])
    }
}

/// Largest lean to the left and right as pointers on an arc.
struct LeanCard: View {
    var left: Double
    var right: Double
    @State private var on = false

    var body: some View {
        Card {
            HStack(spacing: 18) {
                ZStack(alignment: .bottom) {
                    arc(-60, 60).stroke(Color.ink.opacity(0.10), style: .init(lineWidth: 12, lineCap: .round))
                    arc(on ? -min(60, left) : 0, 0).stroke(Color(uiColor: Lean.color(left)), style: .init(lineWidth: 12, lineCap: .round))
                    arc(0, on ? min(60, right) : 0).stroke(Color(uiColor: Lean.color(right)), style: .init(lineWidth: 12, lineCap: .round))
                    BikeIcon(width: 40).foregroundStyle(Color.ink)
                }
                .frame(width: 150, height: 84)
                Stat(value: "\(Int(left.rounded()))°", label: tr("Left"))
                Stat(value: "\(Int(right.rounded()))°", label: tr("Right"))
            }
        }
        .onAppear { withAnimation(.spring(response: 0.9, dampingFraction: 0.75).delay(0.15)) { on = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Largest lean left \(Int(left.rounded())) degrees, right \(Int(right.rounded())) degrees"))
    }

    private func arc(_ a: Double, _ b: Double) -> LeanArc { LeanArc(from: a, to: b) }
}

struct LeanArc: Shape {
    var from: Double
    var to: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { .init(from, to) }
        set { from = newValue.first; to = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        // 60 degrees of lean fill the quarter circle on each side.
        Path { $0.addArc(center: CGPoint(x: r.midX, y: r.maxY - 6), radius: min(r.width / 2, r.height) - 12, startAngle: .degrees(from * 1.5 - 90), endAngle: .degrees(to * 1.5 - 90), clockwise: false) }
    }
}
