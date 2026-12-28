// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension Color {
    /// Accent for symbols, links and signs: strong blue on light (8 : 1), light blue on dark.
    static let brand = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.56, green: 0.70, blue: 1, alpha: 1) : UIColor(red: 0.15, green: 0.30, blue: 0.66, alpha: 1) })
    /// Text and symbols on the accent colour.
    static let onBrand = Color(uiColor: .onBrand)
    /// Almost black for headings and the round buttons, white in dark mode.
    static let ink = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .white : UIColor(red: 0.06, green: 0.10, blue: 0.16, alpha: 1) })
    static let onInk = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })
    /// Background of the pull-up card and the surfaces on it.
    static let ground = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1) : UIColor(red: 0.955, green: 0.963, blue: 0.985, alpha: 1) })
    static let surface = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.13, green: 0.14, blue: 0.18, alpha: 1) : .white })
    static let hairline = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(red: 0.06, green: 0.10, blue: 0.3, alpha: 0.08) })
    static let lavender = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.20, green: 0.22, blue: 0.36, alpha: 1) : UIColor(red: 0.89, green: 0.91, blue: 1, alpha: 1) })
    static let sky = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.12, green: 0.22, blue: 0.32, alpha: 1) : UIColor(red: 0.85, green: 0.94, blue: 1, alpha: 1) })
}

extension UIColor {
    static let onBrand = UIColor { $0.userInterfaceStyle == .dark ? .black : .white }
}

extension Animation {
    /// The one spring for all changes in the interface.
    static let glide = Animation.spring(response: 0.42, dampingFraction: 0.84)
}

/// One view melts into the next: slightly smaller, blurred and transparent.
private struct Morph: ViewModifier {
    var on: Bool
    var y: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.opacity(on ? 0 : 1).blur(radius: on && !still ? 10 : 0).scaleEffect(on && !still ? 0.96 : 1, anchor: .top).offset(y: on && !still ? y : 0)
    }
}
extension AnyTransition {
    static var morph: AnyTransition {
        .asymmetric(insertion: .modifier(active: Morph(on: true, y: 26), identity: Morph(on: false, y: 0)), removal: .modifier(active: Morph(on: true, y: -8), identity: Morph(on: false, y: 0)))
    }
}

extension View {
    /// Glass from iOS 26, the system material before that.
    @ViewBuilder func glass<S: Shape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) { glassEffect(.regular.interactive(), in: shape) } else {
            background(.regularMaterial, in: shape).overlay(shape.stroke(Color.hairline, lineWidth: 1)).shadow(color: .black.opacity(0.12), radius: 14, y: 5)
        }
    }

    func surface(_ radius: CGFloat = 22) -> some View {
        background(Color.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.hairline, lineWidth: 1))
    }
}

/// The one prominent button of a view.
struct MainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(minHeight: 52)
            .foregroundStyle(Color.onInk)
            .background(Color.ink, in: Capsule())
            .opacity(enabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
extension ButtonStyle where Self == MainButtonStyle { static var main: MainButtonStyle { MainButtonStyle() } }

/// The motorcycle symbol, takes the text colour.
struct BikeIcon: View {
    var width: CGFloat
    var body: some View { Image("Motorcycle").resizable().scaledToFit().frame(width: width).accessibilityHidden(true) }
}

/// Cards, tiles and symbols give way when pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
extension ButtonStyle where Self == PressStyle { static var press: PressStyle { PressStyle() } }

/// Round button in the header of a card, tap area 44 points.
struct RoundButton: View {
    var icon: String
    var label: String
    var filled = false
    var action: () -> Void
    var body: some View {
        Button(action: action) { RoundIcon(icon: icon, filled: filled) }.buttonStyle(.press).accessibilityLabel(label)
    }
}

struct RoundIcon: View {
    var icon: String
    var filled = false
    var body: some View {
        Image(systemName: icon).font(.system(size: 17, weight: .bold))
            .foregroundStyle(filled ? Color.onInk : Color.ink)
            .frame(width: 44, height: 44)
            .background(filled ? Color.ink : Color.surface, in: Circle())
            .overlay(Circle().stroke(filled ? .clear : Color.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View { content.frame(maxWidth: .infinity, alignment: .leading).padding(padding).surface() }
}

struct Heading: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.title3.bold()).foregroundStyle(Color.ink).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10).padding(.horizontal, 4).accessibilityAddTraits(.isHeader) }
}

/// Large number with a small unit and a label.
struct Stat: View {
    var value: String
    var unit = ""
    var label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            (Text(value).font(.system(.title2, design: .rounded).weight(.heavy)) + Text(unit.isEmpty ? "" : " \(unit)").font(.system(.subheadline, design: .rounded).weight(.bold)))
                .foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText())
            Text(label).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label).accessibilityValue("\(value) \(unit)")
    }
}

/// Start on the left, destination on the right, the way in between with a dot for the progress.
struct WayLine: View {
    var share: Double
    var body: some View {
        GeometryReader { g in
            let x = 6 + (g.size.width - 12) * min(1, max(0, share)), y = g.size.height / 2
            Path { p in p.move(to: CGPoint(x: 6, y: y)); p.addLine(to: CGPoint(x: g.size.width - 6, y: y)) }.stroke(Color.ink.opacity(0.18), style: .init(lineWidth: 3, lineCap: .round))
            Path { p in p.move(to: CGPoint(x: 6, y: y)); p.addLine(to: CGPoint(x: x, y: y)) }.stroke(Color.ink, style: .init(lineWidth: 3, lineCap: .round))
            Circle().fill(Color.ink).frame(width: 11, height: 11).position(x: x, y: y)
        }
        .frame(height: 14)
        .animation(.linear(duration: 1), value: share)
        .accessibilityHidden(true)
    }
}

/// Fine grid in the header of the detail views.
struct GridPattern: View {
    var body: some View {
        Canvas { c, s in
            var p = Path()
            for x in stride(from: 0, through: s.width, by: 22) { p.move(to: .init(x: x, y: 0)); p.addLine(to: .init(x: x, y: s.height)) }
            for y in stride(from: 0, through: s.height, by: 22) { p.move(to: .init(x: 0, y: y)); p.addLine(to: .init(x: s.width, y: y)) }
            c.stroke(p, with: .color(Color.ink.opacity(0.055)), lineWidth: 1)
        }
        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
        .accessibilityHidden(true)
    }
}

extension Turn {
    var icon: String {
        switch self {
        case .start: return "circle.fill"
        case .destination: return "flag.checkered"
        case .right, .sharpRight: return "arrow.turn.up.right"
        case .left, .sharpLeft: return "arrow.turn.up.left"
        case .slightRight, .keepRight, .exitRight: return "arrow.up.right"
        case .slightLeft, .keepLeft, .exitLeft: return "arrow.up.left"
        case .uturnLeft: return "arrow.uturn.left"
        case .uturnRight: return "arrow.uturn.right"
        case .roundabout: return "arrow.triangle.2.circlepath"
        case .ferry: return "ferry.fill"
        case .merge: return "arrow.merge"
        case .straight: return "arrow.up"
        }
    }
}
