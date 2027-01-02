// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Content of the pull-up card. All views change in place, without new windows.
struct Panel: View {
    @EnvironmentObject private var shell: Shell
    @EnvironmentObject private var model: DashModel
    @EnvironmentObject private var rides: RideStore
    @EnvironmentObject private var nav: Navigator
    @Namespace private var space
    @State private var height: CGFloat = 500
    @State private var test: String?

    /// When collapsed only the header is visible.
    private var small: Bool { height < 170 }
    private var dark: Bool { shell.screen == .home && shell.tab == .pass }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            ZStack(alignment: .top) {
                switch shell.screen {
                case .home: home.transition(.morph)
                case .search: SearchPanel().transition(.morph)
                case .place: PlacePanel().transition(.morph)
                case .route: RoutePanel(space: space).transition(.morph)
                case .plan(let p): PlanPanel(place: p).id(p).transition(.morph)
                case .ride(let id):
                    if let r = rides.rides.first(where: { $0.id == id }) { RidePanel(ride: r, space: space).id(id).transition(.morph) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { background }
        .overlay(alignment: .bottom) { if shell.screen == .home, !small { bar.transition(.move(edge: .bottom).combined(with: .opacity)) } }
        .animation(.glide, value: small)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .environment(\.colorScheme, dark ? .dark : scheme)
        .sensoryFeedback(.impact(weight: .light), trigger: shell.screen)
        .sheet(isPresented: $shell.settings) { SettingsView() }
        .sheet(item: Binding(get: { test.map(TestPage.init) }, set: { test = $0?.id })) { t in
            NavigationStack { if t.id == "buttons" { ButtonsView() } else { WarnerView() } }
        }
        .task {
            test = UserDefaults.standard.string(forKey: "show")
            await rides.nameRides()
        }
        .onChange(of: rides.rides.count) { Task { await rides.nameRides() } }
    }

    private struct TestPage: Identifiable { let id: String }
    @Environment(\.colorScheme) private var scheme

    private var background: some View {
        ZStack(alignment: .top) {
            Color.ground
            // As an overlay, so the gradient does not determine the height of the card.
            Color.clear.overlay(alignment: .top) { LinearGradient(colors: [.lavender, .ground.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 260) }
            if dark {
                LinearGradient(colors: [Color(red: 0.05, green: 0.08, blue: 0.19), Color(red: 0.02, green: 0.03, blue: 0.08)], startPoint: .top, endPoint: .bottom).transition(.opacity)
            }
        }
        .opacity(small ? 0 : 1)
        .ignoresSafeArea()
    }

    // MARK: Start page with three sections

    private var home: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(small ? nav.live.map { tr("Arrival \($0.arrival.formatted(date: .omitted, time: .shortened))") } ?? model.title : shell.tab == .pass ? tr("Passport") : shell.tab.title)
                        .font(small ? .title2.weight(.heavy) : .largeTitle.weight(.heavy)).foregroundStyle(Color.ink)
                        .lineLimit(1).minimumScaleFactor(0.7).contentTransition(.opacity).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                RoundButton(icon: "plus", label: tr("New destination"), filled: true) { shell.show(.search, .large) }
                RoundButton(icon: "gearshape.fill", label: tr("Settings")) { shell.settings = true }
            }
            .padding(.horizontal, 20).padding(.top, small ? 24 : 26).padding(.bottom, 10)
            if !small {
                ZStack(alignment: .top) {
                    switch shell.tab {
                    case .ride: HomePanel(space: space).transition(.morph)
                    case .music: MusicPanel().transition(.morph)
                    case .pass: PassPanel(space: space).transition(.morph)
                    }
                }
            }
        }
    }

    /// Floating bar with the sections, the highlight glides along.
    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(Shell.Tab.allCases) { t in
                let on = shell.tab == t
                Button { shell.open(t) } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            if t == .ride { BikeIcon(width: 36) } else { Image(systemName: t.icon).font(.system(size: 18, weight: .semibold)).symbolEffect(.bounce, value: on) }
                        }
                        .frame(height: 22)
                        Text(t.title).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(on ? Color.brand : Color.ink.opacity(0.7))
                    .frame(width: 84, height: 52)
                    .background { if on { Capsule().fill(Color.ink.opacity(0.09)).matchedGeometryEffect(id: "tab", in: space) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.press)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(5)
        .glass(Capsule())
        .sensoryFeedback(.selection, trigger: shell.tab)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) {
            // Content fades out softly under the bar.
            let end = dark ? Color(red: 0.02, green: 0.03, blue: 0.08) : .ground
            LinearGradient(stops: [.init(color: end.opacity(0), location: 0), .init(color: end.opacity(0.92), location: 0.5), .init(color: end, location: 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 170).offset(y: 60).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Scrolling content with the same margin in all views.
struct Pane<Content: View>: View {
    var bar = false
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, bar ? 96 : 28)
        }
        .scrollIndicators(.hidden)
        // "-bottom YES" shows the end of the view in the screenshot test.
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "bottom") ? .bottom : .top)
    }
}

/// Header of the detail views with a fine grid, stays in place while scrolling.
struct PaneHeader<Buttons: View>: View {
    var over: String
    var title: String
    @ViewBuilder var buttons: Buttons
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(over).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(2)
                Text(title).font(.title2.weight(.heavy)).foregroundStyle(Color.ink).lineLimit(2).minimumScaleFactor(0.75).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 4)
            buttons
        }
        .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 12)
        .background { GridPattern() }
    }
}

extension DashModel {
    /// Connection in words.
    var title: String {
        switch state {
        case .off: return bike == nil ? tr("No bike yet") : tr("Disconnected")
        case .waiting: return tr("Waiting for the bike")
        case .connected: return tr("On the display")
        case .casting: return tr("Mirroring screen")
        }
    }

    /// The state can be told by the shape, even without colour.
    var symbol: String {
        switch state {
        case .off: return "circle.dashed"
        case .waiting: return "antenna.radiowaves.left.and.right"
        case .connected: return "checkmark.circle.fill"
        case .casting: return "rectangle.on.rectangle.angled"
        }
    }

    var color: Color {
        switch state {
        case .off: return .gray
        case .waiting: return .orange
        case .connected: return .green
        case .casting: return .brand
        }
    }
}
