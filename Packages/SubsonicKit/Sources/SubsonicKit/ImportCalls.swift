import Foundation

// The calls the import makes (C75): a playlist made with its songs in one call, and favourites in
// batches. Long requests go as a POST (`longestGET`).

extension SubsonicClient {
    /// A new playlist with these songs in this order (`createPlaylist` with `songId`s). The playlist the
    /// server made, when it gives it back (Navidrome and OpenSubsonic servers do); nil from a server that
    /// answers with no body.
    public func createPlaylist(name: String, songIDs: [String]) async throws -> Playlist? {
        let params = [("name", name)] + songIDs.map { ("songId", $0) }
        return try await get("createPlaylist", params, payload: "playlist", as: Playlist.self).payload
    }

    /// Adds several songs, albums and artists to the favourites in one `star`.
    public func star(songIDs: [String], albumIDs: [String] = [], artistIDs: [String] = []) async throws {
        let params = songIDs.map { ("id", $0) } + albumIDs.map { ("albumId", $0) } + artistIDs.map { ("artistId", $0) }
        guard !params.isEmpty else { return }
        _ = try await get("star", params, payload: nil, as: NoPayload.self)
    }
}
