import Foundation
import Testing
@testable import ImportKit

/// The join's rules (C75): Apple Music's mapping, playlists that go to favourites, a file's "Liked
/// Songs", the one-time offer, the note after a sync, and a removed profile's lists. Made-up names only.
@Suite struct ImportJoinTests {
    private let lanterns = ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour", sourceID: "i.1")
    private let tide = ImportedSong(title: "Low Tide", artist: "Moss & Ember", album: "Low Tide", sourceID: "i.2")
    private let anchor = ImportedSong(title: "Anchor", artist: "Juno Park", album: "Anchor", sourceID: "i.3")

    @Test func appleMusicMapsFavouritesLibrarySongsAndArtists() {
        let library = ImportRoles.appleMusicLibrary(
            playlists: [
                ImportedPlaylist(id: "apple-music:p.1", name: "Road Trip", songs: [tide]),
                ImportedPlaylist(id: "apple-music:p.2", name: "Favorite Songs", songs: [lanterns]),
            ],
            librarySongs: [lanterns, tide, anchor],
            albums: [ImportedAlbum(title: "Harbour", artist: "The Quiet Fields")],
            artists: [ImportedArtist(name: "Juno Park")]
        )
        #expect(library.source == .appleMusic)
        #expect(library.savedSongs.isEmpty)
        #expect(library.playlists.map(\.role) == [.playlist, .favourites, .librarySongs])
        // The library's songs that aren't starred: one group, as the playlist "Apple Music Library".
        let others = library.playlists[2]
        #expect(others.name == "Apple Music Library")
        #expect(others.songs == [tide, anchor])
        #expect(library.kindsOffAtStart == [.artists])
        #expect(library.likedSongCountAtStart == 1)

        let selection = ImportSelection(everythingIn: library)
        #expect(selection.kinds == [.playlists, .savedSongs, .albums])
        #expect(selection.playlists(in: library).map(\.name) == ["Road Trip"])
        #expect(selection.savedSongs(in: library) == [lanterns])
        #expect(selection.artists(in: library).isEmpty)
    }

    @Test func favouritesAreRecognisedByTheirEnglishNamesOnly() {
        #expect(ImportRoles.isAppleFavourites("Favorite Songs"))
        #expect(ImportRoles.isAppleFavourites(" favourite songs "))
        #expect(!ImportRoles.isAppleFavourites("Lieblingssongs"))
        #expect(!ImportRoles.isAppleFavourites("My Favorite Songs 2"))
        // Without a "Favorite Songs" every library song is in the off group.
        let library = ImportRoles.appleMusicLibrary(playlists: [], librarySongs: [lanterns], albums: [], artists: [])
        #expect(library.playlists.map(\.role) == [.librarySongs])
        #expect(!ImportSelection(everythingIn: library).kinds.contains(.savedSongs))
    }

    @Test func switchingLibrarySongsOnMakesTheirPlaylist() {
        let library = ImportRoles.appleMusicLibrary(playlists: [], librarySongs: [lanterns, tide], albums: [], artists: [])
        var selection = ImportSelection(everythingIn: library)
        #expect(selection.playlists(in: library).isEmpty)
        #expect(selection.isEmpty(in: library))
        // Its own switch, whatever the playlists' says.
        selection.leftOutPlaylists.remove(ImportRoles.appleLibraryID)
        selection.kinds.remove(.playlists)
        #expect(selection.playlists(in: library).map(\.name) == ["Apple Music Library"])
    }

    @Test func anyPlaylistCanGoToFavouritesAndBack() {
        let library = ImportedLibrary(
            source: .spotifyDataDownload,
            playlists: [ImportedPlaylist(id: "a", name: "Gym", songs: [tide, lanterns])],
            savedSongs: [lanterns]
        )
        var selection = ImportSelection(everythingIn: library)
        selection.kinds.remove(.savedSongs)
        selection.leftOutPlaylists.insert("a")
        selection.setFavourites("a", true)
        // Marked: not made, its songs with the liked songs (each once), the liked songs switched on again.
        #expect(selection.kinds.contains(.savedSongs))
        #expect(selection.playlists(in: library).isEmpty)
        #expect(selection.savedSongs(in: library) == [lanterns, tide])
        let review = ImportReview(library: library, selection: selection, report: MatchReport())
        #expect(review.parts.map(\.id) == [.savedSongs])
        #expect(review.parts[0].title == "Liked Songs")
        // Back into a playlist.
        selection.setFavourites("a", false)
        #expect(selection.playlists(in: library).map(\.id) == ["a"])
        #expect(selection.savedSongs(in: library) == [lanterns])
    }

    @Test func aFilesLikedSongsStartsAsLikedSongs() throws {
        let csv = """
        Track name,Artist name,Album,Playlist name
        Paper Lanterns,The Quiet Fields,Harbour,Liked Songs
        Low Tide,Moss & Ember,Low Tide,Morning
        """
        let library = try PlaylistCSVReader.read(Data(csv.utf8), fileName: "export.csv")
        #expect(library.playlists.map(\.role) == [.favourites, .playlist])
        let byName = try PlaylistCSVReader.read(Data("title,artist\nAnchor,Juno Park".utf8), fileName: "Spotify Account Data/liked songs.csv")
        #expect(byName.playlists.map(\.role) == [.favourites])
        // Named by the file alone, not the folder it was in.
        #expect(byName.playlists.map(\.name) == ["liked songs"])

        let selection = ImportSelection(everythingIn: library)
        #expect(selection.favouritePlaylists == [library.playlists[0].id])
        #expect(selection.playlists(in: library).map(\.name) == ["Morning"])
        #expect(selection.savedSongs(in: library).map(\.title) == ["Paper Lanterns"])
        // The user can still turn it off.
        var off = selection
        off.kinds.remove(.savedSongs)
        #expect(off.savedSongs(in: library).isEmpty)
    }

    @Test func rolesAndKindsOffSurviveCodableAndOldFilesStillDecode() throws {
        let library = ImportRoles.appleMusicLibrary(
            playlists: [ImportedPlaylist(id: "p", name: "Favorite Songs", songs: [lanterns])],
            librarySongs: [tide], albums: [], artists: [ImportedArtist(name: "Juno Park")]
        )
        let data = try JSONEncoder().encode(library)
        #expect(try JSONDecoder().decode(ImportedLibrary.self, from: data) == library)
        let old = #"{"source":"playlistFile","playlists":[{"id":"x","name":"Mix","songs":[]}],"savedSongs":[],"albums":[],"artists":[],"unreadItems":0}"#
        let decoded = try JSONDecoder().decode(ImportedLibrary.self, from: Data(old.utf8))
        #expect(decoded.playlists[0].role == .playlist)
        #expect(decoded.kindsOffAtStart.isEmpty)
    }

    @Test func mergingKeepsKindsOff() {
        var first = ImportedLibrary(source: .playlistFile)
        first.merge(ImportedLibrary(source: .appleMusic, kindsOffAtStart: [.artists]))
        #expect(first.kindsOffAtStart == [.artists])
    }

    @Test func theOfferIsOncePerAccount() throws {
        let suite = "ImportJoinTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = ImportOfferMemory(defaults: defaults)
        #expect(memory.shouldOffer(account: "a", isFirstSignIn: true, isSuppressed: false))
        #expect(!memory.shouldOffer(account: "a", isFirstSignIn: false, isSuppressed: false))
        #expect(!memory.shouldOffer(account: "a", isFirstSignIn: true, isSuppressed: true))
        memory.settle("a")
        memory.settle("a")
        #expect(!memory.shouldOffer(account: "a", isFirstSignIn: true, isSuppressed: false))
        #expect(memory.shouldOffer(account: "b", isFirstSignIn: true, isSuppressed: false))
        #expect(defaults.stringArray(forKey: ImportOfferMemory.key) == ["a"])
    }

    @Test func theNoteCountsEachSongOnceAndOnlyWhenItChanged() {
        let entry = { MissingEntry(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour", position: 0) }
        let list = MissingList(groups: [
            MissingGroup(kind: .playlist, name: "Road Trip", source: .appleMusic, waits: false, entries: [entry()]),
            MissingGroup(kind: .savedSongs, source: .appleMusic, waits: false, entries: [entry()]),
            MissingGroup(kind: .albums, source: .appleMusic, waits: false, entries: [MissingEntry(title: "Harbour", artist: "The Quiet Fields", position: 0)]),
            MissingGroup(kind: .artists, source: .appleMusic, waits: false, entries: [MissingEntry(title: "Nobody Here", artist: "", position: 0)]),
        ])
        let index = CatalogIndex(
            songs: [CatalogSong(id: "s1", title: "Paper Lanterns", artists: ["The Quiet Fields"], album: "Harbour")],
            albums: [CatalogAlbum(id: "a1", title: "Harbour", artists: ["The Quiet Fields"])],
            artists: [CatalogArtist(id: "r1", name: "The Quiet Fields")]
        )
        let note = MissingArrivalNote(list, index: index)
        #expect(note == MissingArrivalNote(songs: 1, albums: 1, artists: 0))
        #expect(note.text == "1 missing song and 1 album are on your server now")
        #expect(MissingArrivalNote(songs: 5).text == "5 missing songs are on your server now")
        #expect(MissingArrivalNote(albums: 1).text == "1 missing album is on your server now")
        #expect(MissingArrivalNote().text.isEmpty)
        #expect(MissingArrivalNote.shouldShow(2, lastShown: nil))
        #expect(!MissingArrivalNote.shouldShow(2, lastShown: 2))
        #expect(MissingArrivalNote.shouldShow(3, lastShown: 2))
        #expect(!MissingArrivalNote.shouldShow(0, lastShown: 2))
    }

    @Test func aRemovedProfileTakesItsListsWithIt() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ImportJoinTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MissingListStore(directory: directory)
        let gone = UUID(), kept = UUID()
        let list = MissingList(groups: [MissingGroup(kind: .artists, source: .appleMusic, waits: false, entries: [MissingEntry(title: "Juno Park", artist: "", position: 0)])])
        try store.save(list, account: "\(gone.uuidString)-aaaa")
        try store.save(list, account: "\(gone.uuidString)-bbbb")
        try store.save(list, account: "\(kept.uuidString)-aaaa")
        store.remove(profileID: gone)
        #expect(store.load(account: "\(gone.uuidString)-aaaa").isEmpty)
        #expect(store.load(account: "\(gone.uuidString)-bbbb").isEmpty)
        #expect(!store.load(account: "\(kept.uuidString)-aaaa").isEmpty)
    }
}
