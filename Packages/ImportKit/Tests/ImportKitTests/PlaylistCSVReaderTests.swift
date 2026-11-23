import Foundation
import Testing
@testable import ImportKit

/// Made-up CSV files in the shapes export sites write.
@Suite struct PlaylistCSVReaderTests {
    @Test func readsSpotifyStyleHeadersWithTheFileAsThePlaylist() throws {
        let csv = """
        "Track URI","Track Name","Album Name","Artist Name(s)","Release Date","Duration (ms)","Popularity","ISRC","Added At"
        "spotify:track:aaa","Paper Lanterns","Harbour","The Quiet Fields","2020-01-01","245000","10","XX0000000001","2026-01-01T00:00:00Z"
        "spotify:track:bbb","Kettle Song, Part 2","Low Tide","Moss & Ember,The Quiet Fields","2021","201500","5","",""
        """
        let library = try PlaylistCSVReader.read(csv.utf8Data, fileName: "Road Trip.csv")
        #expect(library.source == .playlistFile)
        #expect(library.playlists.map(\.name) == ["Road Trip"])
        #expect(library.playlists[0].songs == [
            ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour", duration: 245, isrc: "XX0000000001", sourceID: "spotify:track:aaa"),
            ImportedSong(title: "Kettle Song, Part 2", artist: "Moss & Ember,The Quiet Fields", album: "Low Tide", duration: 201.5, sourceID: "spotify:track:bbb"),
        ])
    }

    @Test func groupsRowsByAPlaylistColumnInOrder() throws {
        let csv = """
        Track name,Artist name,Album,Playlist name,Type,ISRC
        Paper Lanterns,The Quiet Fields,Harbour,Morning,Playlist,
        Kettle Song,Moss & Ember,Low Tide,Evening,Playlist,
        Glass Harbour,Moss & Ember,,Morning,Playlist,
        Untitled Row Next,Someone,,,Playlist,
        """
        let library = try PlaylistCSVReader.read(csv.utf8Data, fileName: "export.csv")
        #expect(library.playlists.map(\.name) == ["Morning", "Evening", "export"])
        #expect(library.playlists[0].songs.map(\.title) == ["Paper Lanterns", "Glass Harbour"])
        #expect(library.playlists[0].songs[1].album == nil)
        #expect(library.playlists[1].songs.map(\.artist) == ["Moss & Ember"])
        #expect(Set(library.playlists.map(\.id)).count == 3)
    }

    @Test func handlesQuotesLineBreaksAndAByteOrderMark() throws {
        let csv = "\u{FEFF}title,artist,album\r\n\"Line\nBreak\",\"Say \"\"Hi\"\"\",\"A, B\"\r\n\r\nPlain,One,\r\n,No Title,\r\nLast,Two,Three"
        let library = try PlaylistCSVReader.read(csv.utf8Data, fileName: "odd.csv")
        let songs = library.playlists[0].songs
        #expect(songs.map(\.title) == ["Line\nBreak", "Plain", "Last"])
        #expect(songs[0].artist == "Say \"Hi\"")
        #expect(songs[0].album == "A, B")
        #expect(songs[1].album == nil)
        #expect(songs[2].album == "Three")
        #expect(library.unreadItems == 1)
    }

    @Test func readsSemicolonsTabsAndOtherEncodings() throws {
        let semicolons = try PlaylistCSVReader.read("Song;Artist;Length\nCafé Lights;Moss & Ember;4:05\n".utf8Data, fileName: "a.csv")
        #expect(semicolons.playlists[0].songs == [ImportedSong(title: "Café Lights", artist: "Moss & Ember", duration: 245)])

        let tabs = try PlaylistCSVReader.read("Title\tArtist\nTabbed\tSolo Act\n".utf8Data, fileName: "b.tsv")
        #expect(tabs.playlists[0].songs.map(\.artist) == ["Solo Act"])

        let latin1 = try #require("Title,Artist\nCafé,Solo Act\n".data(using: .isoLatin1))
        #expect(try PlaylistCSVReader.read(latin1, fileName: "c.csv").playlists[0].songs[0].title == "Café")

        let utf16 = try #require("Title,Artist\nWide,Solo Act\n".data(using: .utf16))
        #expect(try PlaylistCSVReader.read(utf16, fileName: "d.csv").playlists[0].songs[0].title == "Wide")
    }

    @Test func refusesAFileWithoutATitleColumn() {
        #expect(throws: PlaylistCSVReader.Failure.notAPlaylistFile) {
            try PlaylistCSVReader.read("Date,Amount\n2026-01-01,3\n".utf8Data, fileName: "money.csv")
        }
        #expect(throws: PlaylistCSVReader.Failure.notAPlaylistFile) {
            try PlaylistCSVReader.read(Data(), fileName: "empty.csv")
        }
    }

    @Test func headerOnlyIsAnEmptyPlaylist() throws {
        let library = try PlaylistCSVReader.read("Track Name,Artist Name\n".utf8Data, fileName: "New.csv")
        #expect(library.playlists.map(\.name) == ["New"])
        #expect(library.playlists[0].songs.isEmpty)
    }

    @Test func parsesLengths() {
        #expect(PlaylistCSVReader.parseDuration("245") == 245)
        #expect(PlaylistCSVReader.parseDuration("4:05") == 245)
        #expect(PlaylistCSVReader.parseDuration("1:02:03") == 3723)
        #expect(PlaylistCSVReader.parseDuration("soon") == nil)
        #expect(PlaylistCSVReader.plainName("Artist Name(s)") == "artistnames")
        #expect(PlaylistCSVReader.plainName(" track_name ") == "trackname")
    }
}
