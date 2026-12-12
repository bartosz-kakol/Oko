import Foundation
@preconcurrency import MusicKit
import OkoKit

private func ensureMusicAccess(_ context: ToolContext) async -> ToolFailure? {
    switch MusicAuthorization.currentStatus {
    case .authorized:
        return nil
    case .notDetermined:
        guard await context.ensureForeground() else { return ToolFailure(.requiresForeground, "Permission must be granted with Oko on screen.") }
        return await MusicAuthorization.request() == .authorized ? nil : ToolFailure(.permissionDenied, "Apple Music access is off.")
    default:
        return ToolFailure(.permissionDenied, "Apple Music access is off.")
    }
}

// MARK: play_music

struct PlayMusicExecutor: ToolExecutor {
    struct Input: Decodable {
        let query: String
        let kind: String?
        let source: String?
        let shuffle: Bool?
    }

    let name = ToolName.playMusic

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            guard (1...200).contains(input.query.count) else { return ToolFailure(.invalidArguments, "query must be 1–200 characters.") }
            if let kind = input.kind, !["song", "album", "artist", "playlist", "station", "any"].contains(kind) { return ToolFailure(.invalidArguments, "Unknown kind.") }
            if let source = input.source, !["library", "catalog", "any"].contains(source) { return ToolFailure(.invalidArguments, "Unknown source.") }
            return nil
        } catch {
            return error
        }
    }

    private struct Pick {
        let title: String
        let artist: String?
        let kind: String
        let play: () async throws -> Void
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        if let failure = await ensureMusicAccess(context) { return .failure(call, failure) }
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let kind = input.kind ?? "any"
        let source = input.source ?? "any"
        let player = SystemMusicPlayer.shared

        var pick: Pick?
        // 1. Library playlists.
        if source != "catalog", kind == "playlist" || kind == "any" {
            var request = MusicLibraryRequest<Playlist>()
            request.filter(matching: \.name, contains: input.query)
            if let playlist = try? await request.response().items.first {
                pick = Pick(title: playlist.name, artist: nil, kind: "playlist") {
                    player.queue = SystemMusicPlayer.Queue(for: [playlist])
                }
            }
        }
        // 2. Catalog search.
        if pick == nil, source != "library" {
            guard (try? await MusicSubscription.current.canPlayCatalogContent) == true else {
                return .failure(call, ToolFailure(.unavailable, "no_apple_music_subscription"))
            }
            var search = MusicCatalogSearchRequest(term: input.query, types: Self.types(for: kind))
            search.limit = 5
            search.includeTopResults = true
            if let response = try? await search.response() {
                pick = await Self.choose(from: response, kind: kind, player: player)
            }
        }
        guard let pick else { return .failure(call, ToolFailure(.notFound, "No music matches that request.")) }

        do {
            try await pick.play()
            await context.presenter?.musicWillChange(startsPlayback: true)
            player.state.shuffleMode = (input.shuffle ?? false) ? .songs : .off
            try await player.play()
        } catch {
            return .failure(call, ToolFailure(.internal, "Playback could not start."))
        }
        var confirmation = context.strings.format("tool.play_music.confirmation", pick.title)
        if let artist = pick.artist { confirmation += " — \(artist)" }
        var fields: [String: JSONValue] = ["title": .string(pick.title), "kind": .string(pick.kind)]
        if let artist = pick.artist { fields["artist"] = .string(artist) }
        var outcome = ToolOutcome.success(call, fields: fields, confirmation: confirmation)
        outcome.endsSession = true
        return outcome
    }

    private static func types(for kind: String) -> [any MusicCatalogSearchable.Type] {
        switch kind {
        case "song": [Song.self]
        case "album": [Album.self]
        case "artist": [Artist.self]
        case "playlist": [Playlist.self]
        case "station": [Station.self]
        default: [Song.self, Album.self, Artist.self, Playlist.self, Station.self]
        }
    }

    private static func choose(from response: MusicCatalogSearchResponse, kind: String, player: SystemMusicPlayer) async -> Pick? {
        for result in response.topResults {
            switch result {
            case .song(let song) where kind == "song" || kind == "any":
                return Pick(title: song.title, artist: song.artistName, kind: "song") { player.queue = SystemMusicPlayer.Queue(for: [song]) }
            case .album(let album) where kind == "album" || kind == "any":
                return Pick(title: album.title, artist: album.artistName, kind: "album") { player.queue = SystemMusicPlayer.Queue(for: [album]) }
            case .playlist(let playlist) where kind == "playlist" || kind == "any":
                return Pick(title: playlist.name, artist: nil, kind: "playlist") { player.queue = SystemMusicPlayer.Queue(for: [playlist]) }
            case .station(let station) where kind == "station" || kind == "any":
                return Pick(title: station.name, artist: nil, kind: "station") { player.queue = SystemMusicPlayer.Queue(for: [station]) }
            case .artist(let artist) where kind == "artist" || kind == "any":
                return Pick(title: artist.name, artist: nil, kind: "artist") {
                    let detailed = try await artist.with([.topSongs])
                    let songs = Array(detailed.topSongs ?? [])
                    guard !songs.isEmpty else { throw ToolFailure(.notFound) }
                    player.queue = SystemMusicPlayer.Queue(for: songs)
                }
            default:
                continue
            }
        }
        // No top result of the requested kind: fall back to the typed result lists.
        switch kind {
        case "song": if let song = response.songs.first { return Pick(title: song.title, artist: song.artistName, kind: "song") { player.queue = SystemMusicPlayer.Queue(for: [song]) } }
        case "album": if let album = response.albums.first { return Pick(title: album.title, artist: album.artistName, kind: "album") { player.queue = SystemMusicPlayer.Queue(for: [album]) } }
        case "playlist": if let playlist = response.playlists.first { return Pick(title: playlist.name, artist: nil, kind: "playlist") { player.queue = SystemMusicPlayer.Queue(for: [playlist]) } }
        case "station": if let station = response.stations.first { return Pick(title: station.name, artist: nil, kind: "station") { player.queue = SystemMusicPlayer.Queue(for: [station]) } }
        default: break
        }
        return nil
    }
}

// MARK: music_control

struct MusicControlExecutor: ToolExecutor {
    struct Input: Decodable { let action: String }

    let name = ToolName.musicControl

    func validate(_ call: ToolCall, context: ToolContext) -> ToolFailure? {
        do {
            let input = try call.decode(Input.self)
            return ["pause", "resume", "next", "previous"].contains(input.action) ? nil : ToolFailure(.invalidArguments, "Unknown action.")
        } catch {
            return error
        }
    }

    func run(_ call: ToolCall, context: ToolContext) async -> ToolOutcome {
        guard let input = try? call.decode(Input.self) else { return .failure(call, ToolFailure(.invalidArguments)) }
        let player = SystemMusicPlayer.shared
        // Next and previous change the track only; it plays when the session resumes the music.
        if input.action == "pause" || input.action == "resume" {
            await context.presenter?.musicWillChange(startsPlayback: input.action == "resume")
        }
        do {
            switch input.action {
            case "pause": player.pause()
            case "resume": try await player.play()
            case "next": try await player.skipToNextEntry()
            default: try await player.skipToPreviousEntry()
            }
        } catch {
            return .failure(call, ToolFailure(.unavailable, "Nothing is playing."))
        }
        return .success(call, fields: ["action": .string(input.action)], confirmation: context.strings.string("tool.music_control.\(input.action)"))
    }
}
