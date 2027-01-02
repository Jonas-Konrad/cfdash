// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Bends of a ride: left and right compared, how far the bike leaned, and the best ones to look up on the map.
struct BendCard: View {
    var report: BendReport
    var show: (BendReport.Item) -> Void
    @State private var on = false

    var body: some View {
        let l = report.left, r = report.right
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("Bends")).font(.headline).foregroundStyle(Color.ink)
                if report.items.isEmpty { Text(tr("No bends found in this ride.")).font(.subheadline).foregroundStyle(.secondary) } else {
                    HStack {
                        Stat(value: "\(report.items.count)", label: tr("Bends"))
                        Stat(value: BendReport.lean(l).map { "\(Int($0.rounded()))°" } ?? "–", label: tr("Average left"))
                        Stat(value: BendReport.lean(r).map { "\(Int($0.rounded()))°" } ?? "–", label: tr("Average right"))
                    }
                    if !report.best.isEmpty { compare(BendReport.steps(l), BendReport.steps(r)); best }
                    Text(tr("Counted are bends that change the direction by at least 30°. Lean angle and radius are estimates.")).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { withAnimation(.spring(response: 0.9, dampingFraction: 0.8).delay(0.1)) { on = true } }
    }

    /// Left and right grow from the middle, one row for every 10 degrees.
    private func compare(_ l: [Int], _ r: [Int]) -> some View {
        let top = Double(max(1, (l + r).max() ?? 1)), names = ["0–10°", "10–20°", "20–30°", "30°+"]
        return VStack(spacing: 6) {
            HStack { Text(tr("Left")); Spacer(); Text(tr("Right")) }.font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(0..<4, id: \.self) { i in
                HStack(spacing: 8) {
                    bar(l[i], top, .trailing)
                    Text(names[i]).font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(Color.ink).frame(width: 54)
                    bar(r[i], top, .leading)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("\(names[i]): \(l[i]) left, \(r[i]) right"))
            }
        }
    }

    private func bar(_ n: Int, _ top: Double, _ side: Alignment) -> some View {
        GeometryReader { g in
            HStack(spacing: 6) {
                if side == .trailing { Spacer(minLength: 0); count(n) }
                Capsule().fill(Color.brand).frame(width: n == 0 ? 3 : max(8, (g.size.width - 34) * (on ? Double(n) / top : 0)))
                if side == .leading { count(n); Spacer(minLength: 0) }
            }
            .frame(height: g.size.height)
        }
        .frame(height: 16)
    }

    private func count(_ n: Int) -> some View { Text("\(n)").font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary).fixedSize() }

    private var best: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Most lean")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).padding(.bottom, 2)
            ForEach(report.best.prefix(5)) { i in
                Button { show(i) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: i.bend.right ? "arrow.turn.up.right" : "arrow.turn.up.left").font(.footnote.weight(.bold)).foregroundStyle(Color.brand).frame(width: 32, height: 32).background(Color.lavender, in: Circle()).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(i.bend.right ? tr("Right-hand bend") : tr("Left-hand bend")).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                            Text(tr("at \(Format.decimal(Units.long(i.meters))) \(Units.long)") + " · \(Units.speed(i.speed)) \(Units.speed)").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Text("\(Int((i.lean ?? 0).rounded()))°").font(.system(.headline, design: .rounded).weight(.heavy)).foregroundStyle(Color.ink)
                    }
                    .frame(minHeight: 48)
                }
                .buttonStyle(.press)
                .accessibilityHint(tr("Shows the bend on the map"))
            }
        }
    }
}
