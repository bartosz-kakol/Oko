import Foundation

/// `open.spotify.com` links that the Spotify app handles as Universal Links. Oko uses no Spotify
/// API: it only opens these links, so it never reads Spotify data.
public enum SpotifyLink {
    /// The scheme Spotify registers; `canOpenURL` on it tells whether the app is installed.
    public static let appScheme = "spotify"

    /// The user's Liked Songs.
    public static let likedSongs = URL(string: "https://open.spotify.com/collection/tracks")!

    /// Spotify's search for `query`, or nil if the query is blank.
    public static func search(_ query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // One path segment: `/`, `?` and `#` must not end it early, and spaces become %20.
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/;")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "https://open.spotify.com/search/\(encoded)")
    }
}
