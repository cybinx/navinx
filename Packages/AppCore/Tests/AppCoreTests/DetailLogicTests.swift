@testable import AppCore
import SubsonicKit
import Testing

struct DetailLogicTests {
    @Test func filterMatchesTitleOrArtistIgnoringCase() {
        let songs = [
            Song(id: "1", title: "Morning", artist: "Band"),
            Song(id: "2", title: "Night", artist: "Morning Glory"),
            Song(id: "3", title: "Noon"),
        ]
        #expect(DetailLogic.filter(songs, query: "").count == 3)
        #expect(DetailLogic.filter(songs, query: "  ").count == 3)
        #expect(DetailLogic.filter(songs, query: " MORNING ").map(\.id) == ["1", "2"])
        #expect(DetailLogic.filter(songs, query: "zzz").isEmpty)
    }

    /// C85: a row tapped while a filter is typed plays the whole list, from that song's place in it.
    @Test func filteredTapPlaysTheWholeListFromItsPlace() {
        let songs = (1...5).map { Song(id: "\($0)", title: $0 == 4 ? "Only Match" : "Song \($0)") }
        let rows = DetailLogic.filteredIndexes(songs, query: "only")
        #expect(rows == [3])
        // What the page hands the row: the full list and the place in it, not the filtered one.
        let tapped = rows[0]
        #expect(songs[tapped].id == "4")
        #expect(Array(songs[tapped...]).map(\.id) == ["4", "5"])
    }

    @Test func albumSummary() {
        let album = Album(id: "a", name: "A", year: 2020, genre: "Rock")
        let long = [Song(id: "1", title: "t", duration: 3600), Song(id: "2", title: "t", duration: 125)]
        #expect(DetailLogic.albumSummary(album: album, songs: long) == "2 songs • ROCK • 2020 • 1 HR 2 MIN")
        let short = [Song(id: "1", title: "t", duration: 200)]
        #expect(DetailLogic.albumSummary(album: Album(id: "a", name: "A"), songs: short) == "1 song • 3 MIN")
        #expect(DetailLogic.albumSummary(album: Album(id: "a", name: "A"), songs: []) == "No songs • 0 MIN")
    }

    @Test func sectionsSplitBySongCount() {
        let counts: [Int?] = [nil, 0, 2, 3, 6, 7, 20]
        let albums = counts.enumerated().map { Album(id: "\($0.offset)", name: "x", songCount: $0.element) }
        let sections = DetailLogic.sections(albums)
        #expect(sections.singles.map(\.id) == ["0", "1", "2"])
        #expect(sections.eps.map(\.id) == ["3", "4"])
        #expect(sections.albums.map(\.id) == ["5", "6"])
    }

    /// N101 (D386): the first of album, EP or single among the tags, any case; else the song count.
    @Test func releaseKindFromTagsThenCount() {
        func kind(_ types: [String]?, _ count: Int?) -> DetailLogic.ReleaseKind {
            DetailLogic.releaseKind(Album(id: "a", name: "x", songCount: count, releaseTypes: types))
        }
        #expect(kind(["Single"], 12) == .single)
        #expect(kind(["ep"], 1) == .ep)
        #expect(kind(["ALBUM", "compilation"], 2) == .album)
        #expect(kind(["album", "ep"], 4) == .album)
        #expect(kind(["ep", "album"], 9) == .ep)
        #expect(kind(["mixtape/street", "EP"], 12) == .ep)
        #expect(kind(["album;compilation"], 1) == .album)
        // Only other types, or none: the song count.
        #expect(kind(["compilation"], 14) == .album)
        #expect(kind(["compilation"], 2) == .single)
        #expect(kind(["broadcast"], 5) == .ep)
        #expect(kind([], 4) == .ep)
        #expect(kind(nil, 7) == .album)
        #expect(kind(nil, nil) == .single)
    }

    @Test func sectionsMixTaggedAndUntagged() {
        let albums = [
            Album(id: "tagged-single", name: "a", songCount: 9, year: 2020, releaseTypes: ["single"]),
            Album(id: "count-album", name: "b", songCount: 10, year: 2019),
            Album(id: "tagged-ep", name: "c", songCount: 1, year: 2018, releaseTypes: ["ep"]),
            Album(id: "count-single", name: "d", songCount: 1, year: 2021, releaseTypes: []),
            Album(id: "tagged-album", name: "e", songCount: 3, year: 2022, releaseTypes: ["album"]),
        ]
        let sections = DetailLogic.sections(albums)
        #expect(sections.albums.map(\.id) == ["tagged-album", "count-album"])
        #expect(sections.eps.map(\.id) == ["tagged-ep"])
        #expect(sections.singles.map(\.id) == ["count-single", "tagged-single"])
    }

    /// Newest year first, a same year by month and day, then by name; no year last.
    @Test func newestFirstWithMissingYearsLast() {
        let albums = [
            Album(id: "none-b", name: "Beta"),
            Album(id: "2010", name: "Old", year: 2010),
            Album(id: "none-a", name: "alpha"),
            Album(id: "2020-mar", name: "Zed", year: 2020, originalReleaseDate: ReleaseDate(year: 2020, month: 3, day: 1)),
            Album(id: "2020-nov", name: "Ant", year: 2020, releaseDate: ReleaseDate(year: 2020, month: 11)),
            Album(id: "2020-b", name: "b", year: 2020),
            Album(id: "2020-a", name: "A", year: 2020),
            Album(id: "date-only", name: "Q", originalReleaseDate: ReleaseDate(year: 2015)),
        ]
        #expect(DetailLogic.newestFirst(albums).map(\.id) == [
            "2020-nov", "2020-mar", "2020-a", "2020-b", "date-only", "2010", "none-a", "none-b",
        ])
        #expect(DetailLogic.releaseYear(albums[7]) == 2015)
        #expect(DetailLogic.releaseYear(albums[0]) == nil)
    }

    @Test func artistArtOrder() {
        let info = ArtistInfo(mediumImageURL: "medium", largeImageURL: "large")
        #expect(DetailLogic.artistArt(Artist(id: "1", name: "n", coverArt: "cover"), info: info) == "cover")
        #expect(DetailLogic.artistArt(Artist(id: "1", name: "n"), info: info) == "large")
        #expect(DetailLogic.artistArt(Artist(id: "1", name: "n"), info: ArtistInfo(mediumImageURL: "medium")) == "medium")
        #expect(DetailLogic.artistArt(Artist(id: "1", name: "n", artistImageURL: "image"), info: nil) == "image")
        #expect(DetailLogic.artistArt(Artist(id: "1", name: "n"), info: nil) == "ar-1")
        #expect(DetailLogic.artistArt(Artist(id: "", name: "n"), info: nil) == nil)
    }

    @Test func fallbackArtistOrder() {
        let cached = [Artist(id: "1", name: "Cached")]
        let songs = [Song(id: "s", title: "t", artist: "From Song", artistID: "1")]
        let albums = [Album(id: "a", name: "x", artist: "From Album")]
        #expect(DetailLogic.fallbackArtist(id: "1", cached: cached, songs: songs, albums: albums)?.name == "Cached")
        #expect(DetailLogic.fallbackArtist(id: "1", cached: [], songs: songs, albums: albums)?.name == "From Song")
        #expect(DetailLogic.fallbackArtist(id: "1", cached: [], songs: [], albums: albums)?.name == "From Album")
        #expect(DetailLogic.fallbackArtist(id: "1", cached: [], songs: [], albums: []) == nil)
    }

    @Test func onlyAMissingItemIsNotFound() {
        #expect(DetailLogic.isMissing(SubsonicError.api(code: 70, message: "Data not found")))
        #expect(!DetailLogic.isMissing(SubsonicError.api(code: 40, message: nil)))
        #expect(!DetailLogic.isMissing(SubsonicError.network))
        #expect(!DetailLogic.isMissing(SubsonicError.server(status: 500)))
    }

    @Test func anotherUsersPlaylistIsOnlyChangedByAnAdministrator() {
        let mine = Playlist(id: "1", name: "Mine", owner: "Alice")
        let theirs = Playlist(id: "2", name: "Theirs", owner: "bob")
        let unknown = Playlist(id: "3", name: "Unknown")
        #expect(DetailLogic.canEdit(mine, username: "alice", isAdmin: false))
        #expect(!DetailLogic.canEdit(theirs, username: "alice", isAdmin: false))
        #expect(DetailLogic.canEdit(theirs, username: "alice", isAdmin: true))
        #expect(DetailLogic.canEdit(unknown, username: "alice", isAdmin: false))
        #expect(DetailLogic.canEdit(theirs, username: nil, isAdmin: false))
    }

    @Test func aLastFmBiographyBecomesPlainText() {
        let html = "Radiohead are an English band.&nbsp; Formed in 1985 &amp; named after a song.<br>\n<br/>\n"
            + "<i>\"Creep\"</i> &quot;hit&quot; &#39;92 &#x2014; yes. <a target=\'_blank\' href=\"https://www.last.fm/music/Radiohead\">Read more on Last.fm</a>"
        let expected = "Radiohead are an English band. Formed in 1985 & named after a song.\n\n"
            + "\"Creep\" \"hit\" '92 \u{2014} yes."
        #expect(DetailLogic.plainBiography(html) == expected)
        #expect(DetailLogic.plainBiography("Fish &amp;lt; chips") == "Fish &lt; chips")
        #expect(DetailLogic.plainBiography(" <a href=\"x\">Read more on Last.fm</a> ") == "")
        #expect(DetailLogic.plainBiography("a < b and 5 > 3") == "a < b and 5 > 3")
        #expect(DetailLogic.plainBiography("One   two\n\n\n\nthree") == "One two\n\nthree")
    }
}
