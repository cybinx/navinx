#if DEBUG
import ImportKit
import SubsonicKit

/// A made-up library for trying the import's flow with no Apple Music or Spotify (Debug builds only):
/// a few songs, an album and an artist taken from the saved library, so they are found, and made-up
/// ones that no server has.
public enum ImportSamples {
    @MainActor
    public static func library(from saved: LibraryModel) -> ImportedLibrary {
        let real = Array(saved.allSongs.prefix(3)).map { song in
            ImportedSong(title: song.title, artist: song.artist ?? "", album: song.album, duration: song.duration.map(Double.init))
        }
        let lanterns = ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour", duration: 201)
        let nowhere = ImportedSong(title: "Never Here", artist: "Mara Vell", album: "Elsewhere", duration: 187)
        let tide = ImportedSong(title: "Low Tide", artist: "The Quiet Fields", album: "Harbour", duration: 222)
        var road = [lanterns]
        if real.count > 0 { road.insert(real[0], at: 0) }
        road.append(nowhere)
        if real.count > 1 { road.append(real[1]) }
        var calm = [tide]
        if let first = real.first {
            // Another version of a song the server has: a close match.
            calm.append(ImportedSong(title: first.title + " (Live)", artist: first.artist, album: "Live Somewhere"))
        }
        if real.count > 2 { calm.append(real[2]) }
        let album = saved.allAlbums.first.map { ImportedAlbum(title: $0.name, artist: $0.artist ?? "") }
        let artist = saved.artists.first.map { ImportedArtist(name: $0.name) }
        return ImportedLibrary(
            source: .spotifyDataDownload,
            playlists: [
                ImportedPlaylist(id: "sample:road", name: "C75 test Road Trip", songs: road),
                ImportedPlaylist(id: "sample:calm", name: "C75 test Calm", songs: calm),
            ],
            savedSongs: Array(real.prefix(1)) + [nowhere],
            albums: [album, ImportedAlbum(title: "Elsewhere", artist: "Mara Vell")].compactMap { $0 },
            artists: [artist, ImportedArtist(name: "Mara Vell")].compactMap { $0 },
            unreadItems: 1
        )
    }
}
#endif
