import Foundation
import SubsonicKit

/// An album or a playlist whose songs are taken all at once: "Add all to playlist" and "Download
/// all" (C48, D166: for playlists and albums, a download all
/// or an add all to playlist). Not in the Flutter app.
public enum BatchSource {
    case album(Album)
    case playlist(Playlist)

    public var name: String {
        switch self {
        case .album(let album): album.name
        case .playlist(let playlist): playlist.name
        }
    }

    /// Every song as the server has it now, in order.
    public func songs(client: SubsonicClient) async throws -> [Song] {
        switch self {
        case .album(let album): try await client.album(id: album.id).songs
        case .playlist(let playlist): try await client.playlist(id: playlist.id).songs ?? []
        }
    }
}

/// What "Add all to playlist" did, for its message.
public struct BatchAddResult: Equatable {
    public var added: Int
    /// Already in the playlist (D166: skipped, and said).
    public var skipped: Int

    public init(added: Int, skipped: Int) {
        self.added = added
        self.skipped = skipped
    }

    public func message(playlist: String) -> String {
        func songs(_ count: Int) -> String { count == 1 ? "1 song" : "\(count) songs" }
        if added == 0 {
            if skipped == 0 { return "No songs to add" }
            return skipped == 1 ? "That song is already in \(playlist)" : "All \(skipped) songs are already in \(playlist)"
        }
        let already = skipped == 0 ? "" : " (\(skipped) already there)"
        return "Added \(songs(added)) to \(playlist)\(already)"
    }
}

@MainActor
public enum BatchActions {
    /// Adds every song of `source` to `playlist` in one request, at its end, skipping the songs it
    /// already has (the same check as one song's "Add to Playlist"). If the playlist can't be read,
    /// nothing is added: adding blind would double its songs.
    public static func addAll(_ source: BatchSource, to playlist: Playlist, client: SubsonicClient) async throws -> BatchAddResult {
        let songs = try await source.songs(client: client)
        let existing = try await client.playlist(id: playlist.id).songs ?? []
        let missing = PlaylistMembership.missing(songs, from: existing)
        if !missing.isEmpty {
            try await client.addToPlaylist(id: playlist.id, songIDs: missing.map(\.id))
        }
        return BatchAddResult(added: missing.count, skipped: songs.count - missing.count)
    }
}
