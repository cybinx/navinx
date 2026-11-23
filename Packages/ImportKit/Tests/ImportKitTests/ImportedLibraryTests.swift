import Foundation
import Testing
@testable import ImportKit

@Suite struct ImportedLibraryTests {
    private let song = ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour")

    @Test func mergingKeepsOrderAndMakesPlaylistIDsUnique() {
        var first = ImportedLibrary(
            source: .playlistFile,
            playlists: [ImportedPlaylist(id: "csv:road.csv", name: "Road", songs: [song])],
            savedSongs: [song],
            artists: [ImportedArtist(name: "The Quiet Fields")],
            unreadItems: 1
        )
        let second = ImportedLibrary(
            source: .playlistFile,
            playlists: [
                ImportedPlaylist(id: "csv:road.csv", name: "Road again", songs: []),
                ImportedPlaylist(id: "csv:road.csv", name: "Road thrice", songs: []),
            ],
            savedSongs: [song, ImportedSong(title: "Other", artist: "Someone")],
            artists: [ImportedArtist(name: "The Quiet Fields")],
            unreadItems: 2
        )
        first.merge(second)
        #expect(first.playlists.map(\.id) == ["csv:road.csv", "csv:road.csv#2", "csv:road.csv#3"])
        #expect(first.playlists.map(\.name) == ["Road", "Road again", "Road thrice"])
        #expect(first.savedSongs.map(\.title) == ["Paper Lanterns", "Other"])
        #expect(first.artists.count == 1)
        #expect(first.unreadItems == 3)
        #expect(first.playlistSongCount == 1)
    }

    @Test func roundTripsThroughCodable() throws {
        let library = ImportedLibrary(
            source: .appleMusic,
            playlists: [ImportedPlaylist(id: "p.1", name: "Mix", songs: [song])],
            albums: [ImportedAlbum(title: "Harbour", artist: "The Quiet Fields")]
        )
        let data = try JSONEncoder().encode(library)
        #expect(try JSONDecoder().decode(ImportedLibrary.self, from: data) == library)
        #expect(!library.isEmpty)
        #expect(ImportedLibrary(source: .appleMusic).isEmpty)
    }
}
