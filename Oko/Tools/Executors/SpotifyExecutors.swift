import Foundation
import OkoKit
import UIKit

/// Opens an `open.spotify.com` link in the Spotify app. Universal Links only: without Spotify
/// installed, nothing opens in Safari instead.
/// The music Oko paused is then left paused, so it doesn't start playing while the user is in Spotify.
private func openInSpotify(_ url: URL, call: ToolCall, context: ToolContext) async -> ToolFailure? {
    guard await UIApplication.shared.open(url, options: [.universalLinksOnly: true]) else {
        return ToolFailure(.unavailable, "spotify_not_installed")
    }
    await context.presenter?.musicWillChange(startsPlayback: false)
    return nil
}

// MARK: spotify_search

struct SpotifySearchExecutor: ToolExecutor {
    struct Input: Decodable { let query: String }

    let name = ToolName.spotifySearch

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (1...200).contains(input.query.count), SpotifyLink.search(input.query) != nil else {
                return ToolFailure(.invalidArguments, "query must be 1–200 characters.")
            }
            return nil
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self), let url = SpotifyLink.search(input.query) else {
            return .failure(call, ToolFailure(.invalidArguments))
        }
        if let failure = await openInSpotify(url, call: call, context: context) { return .failure(call, failure) }
        let query = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var outcome = ToolOutcome.success(call, confirmation: context.strings.format("tool.spotify_search.confirmation", query))
        outcome.endsSession = true
        return outcome
    }
}

// MARK: spotify_liked_songs

struct SpotifyLikedSongsExecutor: ToolExecutor {
    let name = ToolName.spotifyLikedSongs

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? { nil }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await openInSpotify(SpotifyLink.likedSongs, call: call, context: context) { return .failure(call, failure) }
        var outcome = ToolOutcome.success(call, confirmation: context.strings.string("tool.spotify_liked_songs.confirmation"))
        outcome.endsSession = true
        return outcome
    }
}
