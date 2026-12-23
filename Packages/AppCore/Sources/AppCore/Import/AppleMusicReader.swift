import ImportKit
import MusicKit

/// Reads the phone's Apple Music library with MusicKit (C75): the playlists with their songs in order,
/// the library's songs, albums and artists, into `ImportedLibrary` as `ImportRoles` maps them. Only library requests and the
/// library playlists' own tracks; nothing of the catalog. Asked only after `MusicAuthorization` says
/// yes. The simulator has no Music library: this is tried on the phone.
public nonisolated enum AppleMusicReader: Sendable {
    /// One request's page, and a ceiling on any one list, so a huge library can't run away.
    public static let requestSize = 500
    public static let itemLimit = 100_000

    @concurrent
    public static func read() async throws -> ImportedLibrary {
        var playlists: [ImportedPlaylist] = []
        for playlist in try await everything(Playlist.self) {
            try Task.checkCancellation()
            let full = try await playlist.with([.tracks])
            var songs: [ImportedSong] = []
            var page = full.tracks
            while let tracks = page {
                songs += tracks.map(importedSong(track:))
                guard tracks.hasNextBatch, songs.count < itemLimit else { break }
                page = try await tracks.nextBatch()
            }
            playlists.append(ImportedPlaylist(id: "apple-music:\(playlist.id.rawValue)", name: playlist.name, songs: songs))
        }
        let librarySongs = try await everything(Song.self).map(importedSong(song:))
        let albums = try await everything(Album.self).map {
            ImportedAlbum(title: $0.title, artist: $0.artistName, sourceID: $0.id.rawValue)
        }
        let artists = try await everything(Artist.self).map {
            ImportedArtist(name: $0.name, sourceID: $0.id.rawValue)
        }
        // The owner's mapping: "Favorite Songs" to favourites (recognised by its name: MusicKit gives no
        // flag, kind or fixed ID for it), the other library songs one group that starts off, the artists
        // off to start.
        return ImportRoles.appleMusicLibrary(playlists: playlists, librarySongs: librarySongs, albums: albums, artists: artists)
    }

    /// Every item of a kind in the library, a page at a time.
    private static func everything<Item: MusicLibraryRequestable>(_ kind: Item.Type) async throws -> [Item] {
        var items: [Item] = []
        var request = MusicLibraryRequest<Item>()
        request.limit = requestSize
        while items.count < itemLimit {
            try Task.checkCancellation()
            request.offset = items.count
            let page = try await request.response().items
            items += page
            if page.count < requestSize { break }
        }
        return items
    }

    private static func importedSong(track: Track) -> ImportedSong {
        ImportedSong(
            title: track.title,
            artist: track.artistName,
            album: track.albumTitle,
            duration: track.duration,
            isrc: track.isrc,
            sourceID: track.id.rawValue
        )
    }

    private static func importedSong(song: Song) -> ImportedSong {
        ImportedSong(
            title: song.title,
            artist: song.artistName,
            album: song.albumTitle,
            duration: song.duration,
            isrc: song.isrc,
            sourceID: song.id.rawValue
        )
    }
}
