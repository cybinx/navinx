import Foundation
import Testing
@testable import ImportKit

@Suite struct ImportFileReaderTests {
    private let libraryJSON = """
    {"tracks": [{"artist": "The Quiet Fields", "album": "Harbour", "track": "Paper Lanterns", "uri": "spotify:track:aaa"}],
     "albums": [{"artist": "The Quiet Fields", "album": "Harbour"}],
     "artists": [{"name": "Moss & Ember"}]}
    """.utf8Data
    private func playlistJSON(_ name: String) -> Data {
        #"{"playlists": [{"name": "\#(name)", "items": [{"track": {"trackName": "Kettle Song", "artistName": "Moss & Ember", "albumName": "Low Tide"}}]}]}"#.utf8Data
    }

    @Test func readsASpotifyZipOpeningOnlyItsLibraryAndPlaylists() throws {
        let zip = TestZip.make([
            TestZip.File(path: "Spotify Account Data/", data: Data()),
            TestZip.File(path: "Spotify Account Data/YourLibrary.json", data: libraryJSON, deflated: true),
            TestZip.File(path: "Spotify Account Data/Playlist10.json", data: playlistJSON("Tenth"), deflated: true),
            TestZip.File(path: "Spotify Account Data/Playlist2.json", data: playlistJSON("Second")),
            // Never opened while the usual names are there: a playlist-shaped file under another name.
            TestZip.File(path: "Spotify Account Data/Userdata.json", data: playlistJSON("Not Read")),
            TestZip.File(path: "__MACOSX/Spotify Account Data/._YourLibrary.json", data: "junk".utf8Data),
            TestZip.File(path: "Spotify Account Data/ReadMeFirst.pdf", data: "%PDF".utf8Data),
        ])
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "my_spotify_data.zip")
        try zip.write(to: url)

        let library = try ImportFileReader.read([url])
        #expect(library.source == .spotifyDataDownload)
        #expect(library.playlists.map(\.name) == ["Second", "Tenth"])
        #expect(library.savedSongs.count == 1)
        #expect(library.albums.count == 1)
        #expect(library.artists.count == 1)
    }

    @Test func readsAFolderAndSingleFilesTogether() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let unpacked = folder.appending(path: "Spotify Account Data")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try playlistJSON("From Folder").write(to: unpacked.appending(path: "Playlist1.json"))
        try "not json".utf8Data.write(to: unpacked.appending(path: "Notes.txt"))
        let csv = folder.appending(path: "Evening.csv")
        try "Track Name,Artist Name(s)\nGlass Harbour,Moss & Ember\n".utf8Data.write(to: csv)

        let library = try ImportFileReader.read([unpacked, csv])
        #expect(library.source == .spotifyDataDownload)
        #expect(library.playlists.map(\.name) == ["From Folder", "Evening"])

        let onlyCSV = try ImportFileReader.read([csv])
        #expect(onlyCSV.source == .playlistFile)
        #expect(onlyCSV.playlistSongCount == 1)
    }

    @Test func triesEveryJSONWhenTheUsualNamesAreMissing() throws {
        #expect(ImportFileReader.wanted(["a/YourLibrary.json", "a/Playlist1.json", "a/Payments.json", "b.csv"])
            == ["a/YourLibrary.json", "a/Playlist1.json", "b.csv"])
        #expect(ImportFileReader.wanted(["a/Library.json", "a/Lists.json"]) == ["a/Library.json", "a/Lists.json"])
        #expect(ImportFileReader.isUsualSpotifyName("x/Playlist12.json"))
        #expect(!ImportFileReader.isUsualSpotifyName("x/PlaylistNotes.json"))
        #expect(ImportFileReader.kind(of: "__MACOSX/._a.json") == nil)
    }

    @Test func saysWhenNothingIsFoundOrTheZipIsBroken() throws {
        #expect(throws: ImportFileReader.Failure.nothingFound) {
            try ImportFileReader.library(from: [("Userdata.json", #"{"username": "x"}"#.utf8Data), ("money.csv", "Date,Amount\n".utf8Data)])
        }
        #expect(throws: ImportFileReader.Failure.nothingFound) {
            try ImportFileReader.library(from: [("YourLibrary.json", #"{"tracks": [], "albums": [], "artists": []}"#.utf8Data)])
        }
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let broken = folder.appending(path: "broken.zip")
        let zip = TestZip.make([TestZip.File(path: "YourLibrary.json", data: libraryJSON, deflated: true)])
        try zip.prefix(zip.count / 2).write(to: broken)
        #expect(throws: ImportFileReader.Failure.damagedArchive) { try ImportFileReader.read([broken]) }
        #expect(throws: ImportFileReader.Failure.unreadable) { try ImportFileReader.read([folder.appending(path: "gone.csv")]) }
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ImportKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
