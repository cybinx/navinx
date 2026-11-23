import Foundation
import ImportKit
import SubsonicKit

/// The import's reads and writes on the signed-in server, as the user (C75): `search3` for what the saved
/// library can't settle, the user's own playlists' names, the playlists and the favourites.
nonisolated struct ImportServerLink: ImportServerSearch, ImportWriter {
    let client: SubsonicClient

    func search(_ query: String) async throws -> CatalogBatch {
        let result = try await client.search(query, artistCount: 5, albumCount: 10, songCount: 20)
        return CatalogBatch(
            songs: result.songs.map(ImportCatalog.song),
            albums: result.albums.map(ImportCatalog.album),
            artists: result.artists.map { CatalogArtist(id: $0.id, name: $0.name) }
        )
    }

    func ownedPlaylistNames() async throws -> [String] {
        let user = client.config.username.trimmingCharacters(in: .whitespaces).lowercased()
        return try await client.playlists()
            .filter { $0.owner.map { $0.lowercased() == user } ?? true }
            .map(\.name)
    }

    func createPlaylist(name: String, songIDs: [String]) async throws -> String {
        let made = try await client.createPlaylist(name: name, songIDs: songIDs)
        if let id = made?.id, !id.isEmpty { return id }
        // A server that gives nothing back: the newest playlist of that name is the one just made.
        let named = try await client.playlists().filter { $0.name == name }
        guard let newest = named.max(by: { ($0.created ?? .distantPast) < ($1.created ?? .distantPast) }) else {
            throw SubsonicError.invalidResponse
        }
        return newest.id
    }

    func playlistSongIDs(_ playlistID: String) async throws -> [String] {
        try await client.playlist(id: playlistID).songs?.map(\.id) ?? []
    }

    func setPlaylistSongs(_ playlistID: String, songIDs: [String]) async throws {
        try await client.setPlaylistSongs(id: playlistID, songIDs: songIDs)
    }

    func favourite(songIDs: [String], albumIDs: [String], artistIDs: [String]) async throws {
        try await client.star(songIDs: songIDs, albumIDs: albumIDs, artistIDs: artistIDs)
    }

    func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// The app's saved library as the matching's index.
nonisolated enum ImportCatalog {
    static func song(_ song: Song) -> CatalogSong {
        CatalogSong(
            id: song.id,
            title: song.title,
            artists: [song.artist].compactMap { $0 } + (song.artists ?? []).map(\.name),
            album: song.album,
            duration: song.duration.map(TimeInterval.init)
        )
    }

    static func album(_ album: Album) -> CatalogAlbum {
        CatalogAlbum(id: album.id, title: album.name, artists: [album.artist].compactMap { $0 } + (album.artists ?? []).map(\.name))
    }

    /// Every song, album and artist the app holds, with the artists the songs and albums credit (the
    /// server's artist list has album artists only). Built off the main thread: a large library takes a
    /// moment.
    @concurrent
    static func index(songs: [Song], albums: [Album], artists: [Artist]) async -> CatalogIndex {
        var credited: [CatalogArtist] = artists.map { CatalogArtist(id: $0.id, name: $0.name) }
        for song in songs {
            let credits = (song.artists ?? []).filter { !$0.id.isEmpty }
            credited += credits.map { CatalogArtist(id: $0.id, name: $0.name) }
            // With no credits, the song's one artist (a joined "A feat. B" would name the wrong one).
            if credits.isEmpty, let id = song.artistID, let name = song.artist { credited.append(CatalogArtist(id: id, name: name)) }
        }
        for album in albums {
            if let id = album.artistID, let name = album.artist { credited.append(CatalogArtist(id: id, name: name)) }
        }
        return CatalogIndex(songs: songs.map(song), albums: albums.map(album), artists: credited)
    }
}
