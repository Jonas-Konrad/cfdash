// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The passport: all rides as glowing lines, records and stamps.
struct PassPanel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var rides: RideStore
    var space: Namespace.ID
    @State private var year: Int?
    @State private var lines: [[Coord]] = []
    @State private var drawn = 0.0
    @State private var km = 0.0
    @State private var picture: URL?
    @Environment(\.accessibilityReduceMotion) private var still

    private var years: [Int] { Array(Set(rides.rides.map { Calendar.current.component(.year, from: $0.trip.start) })).sorted(by: >) }
    private var chosen: [Ride] { rides.rides.filter { year == nil || Calendar.current.component(.year, from: $0.trip.start) == year } }

    var body: some View {
        let list = chosen, s = PassStats(list.map(\.trip)), stamps = Stamp.all(rides.rides.map(\.trip))
        Pane(bar: true) {
            if years.count > 1 {
                Picker(tr("Period"), selection: $year.animation(.glide)) {
                    Text(tr("All time")).tag(Int?.none)
                    ForEach(years.prefix(4), id: \.self) { Text(String($0)).tag(Int?.some($0)) }
                }
                .pickerStyle(.segmented)
            }
            pass(s)
            if list.isEmpty {
                Text(tr("No rides yet. CFDash records as soon as the bike is connected.")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            } else {
                Card {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 18) {
                        Stat(value: Format.distance(max(20, s.longest)).value, unit: Format.distance(max(20, s.longest)).unit, label: tr("Longest ride"))
                        Stat(value: "\(Units.speed(s.top))", unit: Units.speed, label: tr("Top speed"))
                        Stat(value: "\(Units.speed(s.average))", unit: Units.speed, label: tr("Average"))
                        Stat(value: "\(Int(s.climb.rounded()).formatted())", unit: "m", label: tr("Climb"))
                        Stat(value: "\(Int(s.leanLeft.rounded()))°", label: tr("Left"))
                        Stat(value: "\(Int(s.leanRight.rounded()))°", label: tr("Right"))
                    }
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Heading(tr("Stamps"))
                Text(tr("\(stamps.filter(\.done).count) of \(stamps.count)")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.trailing, 4)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 10) {
                ForEach(Array(stamps.enumerated()), id: \.element.id) { i, x in StampView(stamp: x, tilt: Double((i * 37) % 9) - 4) }
            }
            if !list.isEmpty {
                Heading(tr("All rides"))
                LazyVStack(spacing: 10) { ForEach(list) { r in RideCard(ride: r, space: space) } }
            }
            if rides.trip.meters > 0 {
                Button { withAnimation(.glide) { rides.reset() } } label: { Text(tr("Start a new ride")).font(.headline).foregroundStyle(Color.ink).frame(maxWidth: .infinity, minHeight: 50).surface(25) }.buttonStyle(.press)
            }
        }
        .task(id: "\(year ?? 0)-\(list.count)") {
            let l = await rides.lines(list)
            lines = l
            drawn = still ? 1 : 0
            km = still ? Units.long(s.meters) : 0
            withAnimation(.easeInOut(duration: 1.6)) { drawn = 1 }
            withAnimation(.easeOut(duration: 1.2)) { km = Units.long(s.meters) }
            picture = list.isEmpty ? nil : SharePoster.make(name: tr("Passport"), lines: l, over: year.map { tr("My year \(String($0))") } ?? tr("My motorcycle passport"), title: "\(Int(Units.long(s.meters).rounded()).formatted()) \(Units.long)",
                                                           stats: [("\(s.rides)", tr("Rides")), (Format.duration(s.moving), tr("in the saddle")), ("\(Int(max(s.leanLeft, s.leanRight).rounded()))°", tr("Lean angle")), ("\(Int(s.climb.rounded()).formatted()) m", tr("Climb"))])
        }
    }

    private func pass(_ s: PassStats) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(DashModel.shared.bikeName.uppercased()).font(.footnote.weight(.bold)).kerning(1.2)
                Spacer()
                if let picture { ShareLink(item: picture) { Image(systemName: "square.and.arrow.up").font(.headline).frame(width: 44, height: 44) }.accessibilityLabel(tr("Share passport as image")) }
            }
            .foregroundStyle(.white.opacity(0.85)).frame(minHeight: 44)
            Glow(lines: lines, share: drawn).frame(height: 210).accessibilityHidden(true)
            CountUp(value: km).font(.system(size: 52, weight: .heavy, design: .rounded)).foregroundStyle(.white).minimumScaleFactor(0.5).lineLimit(1)
                .accessibilityLabel("\(Int(Units.long(s.meters).rounded())) \(Units.long)")
            HStack {
                Stat(value: "\(s.rides)", label: s.rides == 1 ? tr("Ride") : tr("Rides"))
                Stat(value: "\(s.days)", label: s.days == 1 ? tr("Riding day") : tr("Riding days"))
                Stat(value: Format.duration(s.moving), label: tr("in the saddle"))
            }
            .padding(.top, 8)
        }
        .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 18)
        .background { PassGround() }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 1))
    }
}

private struct PassGround: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.15, blue: 0.36), Color(red: 0.04, green: 0.06, blue: 0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
            GridPattern().environment(\.colorScheme, .dark)
        }
    }
}

/// Glowing lines: a soft shine with the bright core on top.
private struct Glow: View {
    var lines: [[Coord]]
    var share: Double
    var body: some View {
        let s = TrackShape(lines: lines).trim(from: 0, to: share)
        ZStack {
            s.stroke(Color(red: 1, green: 0.42, blue: 0.12).opacity(0.75), style: .init(lineWidth: 7, lineCap: .round, lineJoin: .round)).blur(radius: 7)
            s.stroke(LinearGradient(colors: [Color(red: 1, green: 0.85, blue: 0.5), Color(red: 1, green: 0.50, blue: 0.20)], startPoint: .topLeading, endPoint: .bottomTrailing), style: .init(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
        }
        .padding(14)
    }
}

/// Counts up visibly.
private struct CountUp: View, Animatable {
    var value: Double
    var animatableData: Double { get { value } set { value = newValue } }
    var body: some View { Text("\(Int(value.rounded()).formatted()) \(Units.long)").monospacedDigit() }
}

private struct StampView: View {
    var stamp: Stamp
    var tilt: Double
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().stroke(stamp.done ? Color.orange : Color.ink.opacity(0.14), style: .init(lineWidth: 2.5, dash: stamp.done ? [] : [4, 4]))
                if !stamp.done { Circle().trim(from: 0, to: max(0.001, stamp.progress)).stroke(Color.orange.opacity(0.6), style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90)) }
                Circle().fill(stamp.done ? Color.orange.opacity(0.18) : .clear).padding(5)
                Image(systemName: stamp.icon).font(.title2).foregroundStyle(stamp.done ? Color.orange : Color.ink.opacity(0.35))
            }
            .frame(width: 66, height: 66).rotationEffect(.degrees(stamp.done ? tilt : 0))
            Text(stamp.title).font(.footnote.weight(.bold)).foregroundStyle(stamp.done ? Color.ink : .secondary).lineLimit(1).minimumScaleFactor(0.75)
            Text(stamp.detail).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
        }
        .padding(10).frame(maxWidth: .infinity).surface(20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(stamp.title), \(stamp.detail)")
        .accessibilityValue(stamp.done ? tr("Collected") : tr("\(Int(stamp.progress * 100)) percent"))
    }
}

/// Portrait image for sharing, without a map and without places except in the title.
@MainActor
enum SharePoster {
    static func make(name: String, lines: [[Coord]], over: String, title: String, stats: [(String, String)]) -> URL? {
        let v = VStack(alignment: .leading, spacing: 0) {
            Text(over).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            Text(title).font(.system(size: 30, weight: .heavy)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6)
            Glow(lines: lines, share: 1).frame(maxHeight: .infinity).padding(.vertical, 14)
            HStack(alignment: .top) {
                ForEach(Array(stats.enumerated()), id: \.offset) { _, s in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.0).font(.system(size: 18, weight: .heavy, design: .rounded)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                        Text(s.1).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("\(DashModel.shared.bikeName.uppercased()) · CFDash").font(.system(size: 11, weight: .bold)).kerning(1).foregroundStyle(.white.opacity(0.5)).padding(.top, 18)
        }
        .padding(26).frame(width: 360, height: 480).background { PassGround() }.environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .large)
        let r = ImageRenderer(content: v)
        r.scale = 3
        guard let d = r.uiImage?.jpegData(compressionQuality: 0.92) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).jpg")
        return (try? d.write(to: url)) == nil ? nil : url
    }
}
