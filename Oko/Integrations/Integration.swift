import Foundation
import OkoKit
import UIKit

/// An optional, bundled set of tools for another app or service. Off by default. Its tools are
/// sent to the model only while it is on and all its requirements are met.
nonisolated enum IntegrationID: String, CaseIterable, Codable, Sendable, Identifiable {
    case spotify

    var id: String { rawValue }
}

/// Something that must hold for an integration to work.
enum IntegrationRequirement: Hashable {
    /// An app is installed, detected by whether its URL scheme can be opened. The scheme must be
    /// listed in `LSApplicationQueriesSchemes`, or the check always fails.
    case appInstalled(scheme: String, appName: String)

    var isMet: Bool {
        switch self {
        case .appInstalled(let scheme, _):
            #if DEBUG
            // `-OkoUITestInstalledApps spotify,…`: demo mode pretends these apps are installed.
            if AppConfig.current.isUITestMode, Self.uiTestInstalledSchemes.contains(scheme) { return true }
            #endif
            guard let url = URL(string: "\(scheme)://") else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }

    #if DEBUG
    private static let uiTestInstalledSchemes: Set<String> = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-OkoUITestInstalledApps"), index + 1 < arguments.count else { return [] }
        return Set(arguments[index + 1].split(separator: ",").map(String.init))
    }()
    #endif

    var title: String {
        switch self {
        case .appInstalled(_, let appName): String(localized: "\(appName) app installed")
        }
    }

    var unmetHint: String {
        switch self {
        case .appInstalled(_, let appName): String(localized: "Install \(appName) from the App Store.")
        }
    }
}

/// What the user reads about one tool on the integration's page. The model gets the tool's
/// description from `tools.json` instead; this text is never sent.
struct IntegrationTool: Identifiable {
    let name: ToolName
    let title: String
    let summary: String
    let systemImage: String

    var id: ToolName { name }
}

struct Integration: Identifiable {
    let id: IntegrationID
    let title: String
    let summary: String
    let systemImage: String
    let requirements: [IntegrationRequirement]
    /// Must list exactly the tools.json tools whose `integration` is `id` (a test checks this).
    let tools: [IntegrationTool]

    var unmetRequirements: [IntegrationRequirement] { requirements.filter { !$0.isMet } }

    static let all: [Integration] = [.spotify]

    static func with(_ id: IntegrationID) -> Integration {
        all.first { $0.id == id }!
    }

    static let spotify = Integration(
        id: .spotify,
        title: "Spotify",
        summary: String(localized: "Oko only opens Spotify: it doesn't sign in or read your Spotify data, and you start playback there."),
        systemImage: "music.note.list",
        requirements: [.appInstalled(scheme: SpotifyLink.appScheme, appName: "Spotify")],
        tools: [
            IntegrationTool(
                name: .spotifySearch,
                title: String(localized: "Search"),
                summary: String(localized: "Opens Spotify's search for what you ask for, like an artist, album, song or playlist."),
                systemImage: "magnifyingglass"
            ),
            IntegrationTool(
                name: .spotifyLikedSongs,
                title: String(localized: "Liked Songs"),
                summary: String(localized: "Opens your Liked Songs in Spotify."),
                systemImage: "heart"
            ),
        ]
    )
}

/// The app Oko uses for music requests that don't name one.
nonisolated enum MusicProvider: String, CaseIterable, Codable, Sendable, Identifiable {
    case appleMusic = "apple_music"
    case spotify

    var id: String { rawValue }

    var name: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        }
    }

    /// The integration it needs, if any.
    var integration: IntegrationID? {
        switch self {
        case .appleMusic: nil
        case .spotify: .spotify
        }
    }
}

/// The integrations and default music app for one session, fixed at its start: tools and
/// context must not change mid-conversation (see Conversation's thinking-block rule).
struct IntegrationSnapshot: Equatable {
    var active: Set<IntegrationID>
    var musicProvider: MusicProvider

    /// Integrations that are on and whose requirements are met. A default music app whose
    /// integration isn't active falls back to Apple Music.
    @MainActor
    static func current(_ settings: SettingsStore) -> IntegrationSnapshot {
        let active = Set(Integration.all.filter { settings.enabledIntegrations.contains($0.id) && $0.unmetRequirements.isEmpty }.map(\.id))
        return resolve(enabled: active, preferred: settings.defaultMusicProvider)
    }

    static func resolve(enabled active: Set<IntegrationID>, preferred: MusicProvider) -> IntegrationSnapshot {
        var provider = preferred
        if let needed = preferred.integration, !active.contains(needed) { provider = .appleMusic }
        return IntegrationSnapshot(active: active, musicProvider: provider)
    }

    static let none = IntegrationSnapshot(active: [], musicProvider: .appleMusic)

    /// For the request body: raw integration ids, and the provider only when it isn't the default.
    var integrationNames: Set<String> { Set(active.map(\.rawValue)) }
    var contextMusicProvider: String? { musicProvider == .appleMusic ? nil : musicProvider.rawValue }
}
