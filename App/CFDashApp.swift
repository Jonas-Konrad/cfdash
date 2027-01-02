// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

@main
struct CFDashApp: App {
    @StateObject private var model = DashModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(model.language)
                .environment(\.locale, Language.shared.locale)
                .environmentObject(model)
                .environmentObject(model.navigator)
                .environmentObject(model.spotify)
                .environmentObject(model.rides)
                .environmentObject(model.buttons)
                .environmentObject(model.warner)
                .tint(.brand)
                .onOpenURL { url in if url.isFileURL { model.open(file: url) } else { model.takeShared() } }
        }
        .onChange(of: phase, initial: true) { _, new in model.phaseChanged(new) }
    }
}
