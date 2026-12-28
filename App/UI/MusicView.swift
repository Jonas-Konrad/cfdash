// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct MusicPanel: View {
    @EnvironmentObject private var spotify: Spotify
    @State private var leaving = false

    var body: some View {
        if spotify.signedIn || spotify.track != nil { player } else { SpotifySetup() }
    }

    private var player: some View {
        Pane(bar: true) {
            if let t = spotify.track {
                VStack(spacing: 18) {
                    HStack(spacing: 16) {
                        cover(t).frame(width: 116, height: 116).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)).shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                            .scaleEffect(t.playing ? 1 : 0.92).animation(.glide, value: t.playing)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(t.title).font(.title2.weight(.heavy)).foregroundStyle(Color.ink).lineLimit(3).minimumScaleFactor(0.8)
                            Text(t.artist).font(.headline).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .id(t.id).transition(.morph)
                    TimelineView(.periodic(from: .now, by: 1)) { c in
                        VStack(spacing: 6) {
                            ProgressView(value: min(t.position(c.date), max(1, t.duration)), total: max(1, t.duration)).tint(Color.ink)
                            HStack { Text(Format.clock(t.position(c.date))); Spacer(); Text(Format.clock(t.duration)) }.font(.system(.caption, design: .rounded).weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    Controls(size: 34).foregroundStyle(Color.ink)
                }
                .padding(18).surface(28)
                .animation(.glide, value: t.id)
                if !t.next.isEmpty {
                    Card { HStack(spacing: 12) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward").foregroundStyle(Color.brand).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) { Text(tr("Then")).font(.footnote).foregroundStyle(.secondary); Text(t.next).font(.headline).foregroundStyle(Color.ink) }
                    } }
                }
            } else {
                Card { ContentUnavailableView(tr("Nothing is playing"), systemImage: "music.note", description: Text(tr("Start the music in Spotify and it appears here and on the display."))) }
            }
            if let p = spotify.problem { Text(p).font(.subheadline).foregroundStyle(.orange) }
            HStack(spacing: 10) {
                Link(destination: URL(string: "spotify:")!) { TileFace(icon: "arrow.up.forward.app", text: tr("Open Spotify")) }.buttonStyle(.press)
                if spotify.signedIn { Tile(icon: "rectangle.portrait.and.arrow.right", text: tr("Sign out")) { leaving = true } }
            }
        }
        .confirmationDialog(tr("Sign out of Spotify?"), isPresented: $leaving, titleVisibility: .visible) {
            Button(tr("Sign out"), role: .destructive) { spotify.signOut() }
        } message: { Text(tr("The display then shows no music until you sign in again.")) }
    }

    @ViewBuilder private func cover(_ t: Track) -> some View {
        if let c = t.cover { Image(decorative: c, scale: 1).resizable().scaledToFill() } else {
            RoundedRectangle(cornerRadius: 20).fill(.quaternary)
        }
    }
}

struct Controls: View {
    @EnvironmentObject private var spotify: Spotify
    var size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.4) {
            key("backward.fill", tr("Previous track")) { spotify.previous() }
            key(spotify.track?.playing == true ? "pause.fill" : "play.fill", spotify.track?.playing == true ? tr("Pause") : tr("Play")) { spotify.toggle() }
            key("forward.fill", tr("Next track")) { spotify.next() }
        }
    }

    /// Tap area of at least 44 by 44 points.
    private func key(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: size * 0.8)).frame(width: max(44, size * 1.7), height: max(44, size * 1.7)) }
            .buttonStyle(.press).accessibilityLabel(label)
    }
}

struct MusicBar: View {
    @EnvironmentObject private var spotify: Spotify

    var body: some View {
        Card {
            HStack(spacing: 12) {
                if let c = spotify.track?.cover { Image(decorative: c, scale: 1).resizable().frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                VStack(alignment: .leading) {
                    Text(spotify.track?.title ?? "").font(.headline).foregroundStyle(Color.ink).lineLimit(1)
                    Text(spotify.track?.artist ?? "").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Controls(size: 22).foregroundStyle(Color.ink)
            }
        }
    }
}

struct SpotifySetup: View {
    @EnvironmentObject private var spotify: Spotify

    var body: some View {
        List {
            Section {
                Text(tr("Spotify requires a personal client ID for independent apps. This is done once, is free and takes about three minutes. You need Spotify Premium."))
            }
            Section(tr("One-time setup")) {
                Link(tr("1. Open the Spotify developer page and sign in"), destination: URL(string: "https://developer.spotify.com/dashboard")!)
                Text(tr("2. Choose “Create app”, enter a name such as “CFDash” and tick “Web API” under APIs"))
                HStack {
                    Text(tr("3. Enter this redirect URI:\n\(Spotify.redirect)"))
                    Spacer()
                    Button(tr("Copy")) { UIPasteboard.general.string = Spotify.redirect }.buttonStyle(.bordered)
                }
                Text(tr("4. Save and paste the client ID here"))
                TextField(tr("Client ID"), text: $spotify.clientID).textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                Button { spotify.signIn() } label: { Text(tr("Sign in to Spotify")).frame(maxWidth: .infinity) }.buttonStyle(.main).disabled(spotify.clientID.isEmpty)
            }
            if let p = spotify.problem { Text(p).foregroundStyle(.orange) }
        }
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 90, for: .scrollContent)
    }
}
