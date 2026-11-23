import Foundation
import Testing
@testable import ImportKit

/// Made-up files in the shape assumed for Spotify's account data (`docs/log/C75.md`): no real names.
@Suite struct SpotifyDataReaderTests {
    @Test func readsACompleteLibraryFile() throws {
        let json = """
        {
          "tracks": [
            {"artist": "The Quiet Fields", "album": "Harbour", "track": "Paper Lanterns", "uri": "spotify:track:aaa"},
            {"artist": "Moss & Ember", "album": "Low Tide", "track": "Kettle Song", "uri": "spotify:track:bbb"}
          ],
          "albums": [{"artist": "The Quiet Fields", "album": "Harbour", "uri": "spotify:album:ccc"}],
          "shows": [{"name": "A Made-Up Podcast", "publisher": "Nobody", "uri": "spotify:show:ddd"}],
          "episodes": [{"name": "Episode 1", "show": "A Made-Up Podcast", "uri": "spotify:episode:eee"}],
          "bannedTracks": [],
          "artists": [{"name": "Moss & Ember", "uri": "spotify:artist:fff"}],
          "bannedArtists": [],
          "other": []
        }
        """
        let library = try #require(SpotifyDataReader.read(json.utf8Data, fileName: "YourLibrary.json"))
        #expect(library.source == .spotifyDataDownload)
        #expect(library.savedSongs == [
            ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour", sourceID: "spotify:track:aaa"),
            ImportedSong(title: "Kettle Song", artist: "Moss & Ember", album: "Low Tide", sourceID: "spotify:track:bbb"),
        ])
        #expect(library.albums == [ImportedAlbum(title: "Harbour", artist: "The Quiet Fields", sourceID: "spotify:album:ccc")])
        #expect(library.artists == [ImportedArtist(name: "Moss & Ember", sourceID: "spotify:artist:fff")])
        #expect(library.playlists.isEmpty)
        #expect(library.unreadItems == 0)
    }

    @Test func readsAPlaylistFileWithEpisodesAndLocalFiles() throws {
        let json = """
        {"playlists": [
          {"name": "Road Trip", "lastModifiedDate": "2026-01-02", "collaborators": [], "description": null, "numberOfFollowers": 0,
           "items": [
             {"track": {"trackName": "Paper Lanterns", "artistName": "The Quiet Fields", "albumName": "Harbour", "trackUri": "spotify:track:aaa"},
              "episode": null, "audiobook": null, "localTrack": null, "addedDate": "2026-01-01"},
             {"track": null, "episode": {"episodeName": "Episode 1", "showName": "A Made-Up Podcast", "episodeUri": "spotify:episode:eee"},
              "audiobook": null, "localTrack": null, "addedDate": "2026-01-01"},
             {"track": null, "episode": null, "audiobook": null,
              "localTrack": {"uri": "spotify:local:Moss+%26+Ember:Low+Tide:Kettle+Song:213"}, "addedDate": "2026-01-01"},
             {"track": null, "episode": null, "audiobook": {"audiobookName": "A Book", "audiobookUri": "spotify:audiobook:x"},
              "localTrack": null, "addedDate": "2026-01-01"}
           ]},
          {"name": "Empty One", "items": []}
        ]}
        """
        let library = try #require(SpotifyDataReader.read(json.utf8Data, fileName: "Playlist1.json"))
        #expect(library.playlists.map(\.name) == ["Road Trip", "Empty One"])
        #expect(library.playlists.map(\.id) == ["spotify-file:Playlist1:0", "spotify-file:Playlist1:1"])
        let songs = library.playlists[0].songs
        #expect(songs.map(\.title) == ["Paper Lanterns", "Kettle Song"])
        #expect(songs[1] == ImportedSong(
            title: "Kettle Song", artist: "Moss & Ember", album: "Low Tide", duration: 213,
            sourceID: "spotify:local:Moss+%26+Ember:Low+Tide:Kettle+Song:213"
        ))
        #expect(library.unreadItems == 2)
        #expect(library.savedSongs.isEmpty)
    }

    @Test func readsSparseEntries() throws {
        let json = """
        {"playlists": [{"items": [
          {"track": {"trackName": "No Album Here", "artistName": "Solo Act"}},
          {"track": {"trackName": "Nobody Credited"}},
          {"track": {"artistName": "Title Missing"}}
        ]}]}
        """
        let library = try #require(SpotifyDataReader.read(json.utf8Data, fileName: "Playlist7.json"))
        #expect(library.playlists.map(\.name) == ["Playlist 1"])
        #expect(library.playlists[0].songs == [
            ImportedSong(title: "No Album Here", artist: "Solo Act"),
            ImportedSong(title: "Nobody Credited", artist: ""),
        ])
        #expect(library.unreadItems == 1)
    }

    @Test func readsRenamedKeysAndOtherShapes() throws {
        // Another spelling of each field, artists as a list, a length in milliseconds, a bare array.
        let json = """
        [{"name": "Renamed", "items": [
          {"track": {"name": "Glass Harbour", "artists": [{"name": "Moss & Ember"}, "The Quiet Fields"], "album": "Low Tide",
                     "duration_ms": 201500, "isrc": "XX0000000001", "uri": "spotify:track:ggg"}}
        ]}]
        """
        let library = try #require(SpotifyDataReader.read(json.utf8Data, fileName: "something.json"))
        #expect(library.playlists[0].songs == [ImportedSong(
            title: "Glass Harbour", artist: "Moss & Ember, The Quiet Fields", album: "Low Tide",
            duration: 201.5, isrc: "XX0000000001", sourceID: "spotify:track:ggg"
        )])
        // A library file whose artists are plain names.
        let names = try #require(SpotifyDataReader.read(#"{"artists": ["Solo Act", ""]}"#.utf8Data, fileName: "x.json"))
        #expect(names.artists == [ImportedArtist(name: "Solo Act")])
    }

    @Test func passesOverOtherFiles() {
        #expect(SpotifyDataReader.read("not json at all".utf8Data, fileName: "a.json") == nil)
        #expect(SpotifyDataReader.read(#"{"username": "someone", "country": "XX"}"#.utf8Data, fileName: "Userdata.json") == nil)
        #expect(SpotifyDataReader.read(#"[{"endTime": "2026-01-01 10:00", "msPlayed": 1000}]"#.utf8Data, fileName: "StreamingHistory0.json") == nil)
        #expect(SpotifyDataReader.read(Data(), fileName: "empty.json") == nil)
    }
}
