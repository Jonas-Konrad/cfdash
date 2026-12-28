// SPDX-License-Identifier: AGPL-3.0-or-later
import AppIntents

/// For Shortcuts, Siri and the Action button. "Connect" belongs in the automation "Wi-Fi: joined CFMOTO-…".
struct ConnectIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to the bike"
    static let description = IntentDescription("Starts the picture on the display without opening CFDash.")

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.connect()
        // iOS gives the app little time here. Location must be running by then.
        try await Task.sleep(for: .seconds(4))
        return .result()
    }
}

struct DisconnectIntent: AppIntent {
    static let title: LocalizedStringResource = "Disconnect from the bike"

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.disconnect()
        return .result()
    }
}

struct NextPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Next page on the display"

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.step(1)
        return .result()
    }
}

struct ShowPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Show page on the display"
    @Parameter(title: "Page") var page: PageChoice

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.page = Page(rawValue: page.rawValue) ?? .map
        return .result()
    }
}

enum PageChoice: String, AppEnum {
    case map, split, music, ride
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    static let caseDisplayRepresentations: [PageChoice: DisplayRepresentation] = [
        .map: "Map", .split: "Map and music", .music: "Music", .ride: "Ride data",
    ]
}

struct WarnerOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Show speed camera app symbol"
    static let description = IntentDescription("Tells CFDash that your speed camera app is running. Goes after the action that starts the app.")

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.warner.answered()
        return .result()
    }
}

struct WarnerOffIntent: AppIntent {
    static let title: LocalizedStringResource = "Hide speed camera app symbol"

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.warner.ended()
        return .result()
    }
}

struct NavigateIntent: AppIntent {
    static let title: LocalizedStringResource = "Navigate to a destination"
    static let description = IntentDescription("Takes an address or a link from Google Maps or Apple Maps.")
    @Parameter(title: "Destination or link", requestValueDialog: "Where to?") var target: String

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.navigator.open(target)
        try await Task.sleep(for: .seconds(8))
        return .result()
    }
}

struct StopNavigationIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop navigation"

    @MainActor
    func perform() async throws -> some IntentResult {
        DashModel.shared.navigator.stop()
        return .result()
    }
}

struct CFDashShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectIntent(), phrases: ["Connect \(.applicationName)", "Start \(.applicationName)"], shortTitle: "Connect", systemImageName: "motorcycle")
        AppShortcut(intent: NextPageIntent(), phrases: ["Next page in \(.applicationName)", "\(.applicationName) next"], shortTitle: "Next page", systemImageName: "rectangle.stack")
        AppShortcut(intent: ShowPageIntent(), phrases: ["Show \(\.$page) in \(.applicationName)"], shortTitle: "Show page", systemImageName: "map")
        AppShortcut(intent: NavigateIntent(), phrases: ["Navigate with \(.applicationName)"], shortTitle: "Navigate", systemImageName: "arrow.triangle.turn.up.right.diamond")
        AppShortcut(intent: StopNavigationIntent(), phrases: ["Stop navigation in \(.applicationName)"], shortTitle: "Stop navigation", systemImageName: "xmark.circle")
    }
}
