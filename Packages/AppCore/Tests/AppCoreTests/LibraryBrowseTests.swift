@testable import AppCore
import Foundation
import SubsonicKit
import Testing

/// M4 (D311): the Mac's Albums, Artists and Songs lists' sorts and filter.
struct LibraryBrowseTests {
    private let albums = [
        Album(id: "1", name: "Blonde", artist: "Frank Ocean", year: 2016, created: Date(timeIntervalSince1970: 100)),
        Album(id: "2", name: "alpha", artist: "Björk", year: nil, created: Date(timeIntervalSince1970: 300)),
        Album(id: "3", name: "Channel Orange", artist: "Frank Ocean", year: 2012, created: nil),
        Album(id: "4", name: "Album 10", artist: "Zed", year: 2020, created: Date(timeIntervalSince1970: 200)),
        Album(id: "5", name: "Album 9", artist: "Zed", year: 2020),
    ]

    @Test func albumSorts() {
        #expect(LibraryBrowse.albums(albums, sort: .name, filter: "").map(\.id) == ["5", "4", "2", "1", "3"])
        #expect(LibraryBrowse.albums(albums, sort: .artist, filter: "").map(\.id) == ["2", "3", "1", "5", "4"])
        #expect(LibraryBrowse.albums(albums, sort: .year, filter: "").map(\.id) == ["5", "4", "1", "3", "2"])
        #expect(LibraryBrowse.albums(albums, sort: .dateAdded, filter: "").map(\.id) == ["2", "4", "1", "5", "3"])
    }

    @Test func albumFilterTakesEveryWordIgnoringCaseAndAccents() {
        #expect(LibraryBrowse.albums(albums, sort: .name, filter: "frank ORANGE").map(\.id) == ["3"])
        #expect(LibraryBrowse.albums(albums, sort: .name, filter: "bjork").map(\.id) == ["2"])
        #expect(LibraryBrowse.albums(albums, sort: .name, filter: "  ").count == 5)
    }

    @Test func artistSorts() {
        let artists = [
            Artist(id: "a", name: "Zed", albumCount: 2),
            Artist(id: "b", name: "abba", albumCount: 9),
            Artist(id: "c", name: "Frank", albumCount: 2),
        ]
        #expect(LibraryBrowse.artists(artists, sort: .name, filter: "").map(\.id) == ["b", "c", "a"])
        #expect(LibraryBrowse.artists(artists, sort: .albumCount, filter: "").map(\.id) == ["b", "c", "a"])
        #expect(LibraryBrowse.artists(artists, sort: .name, filter: "ze").map(\.id) == ["a"])
    }

    @Test func songFilterKeepsTheLibraryOrder() {
        let songs = [
            Song(id: "1", title: "Nights", album: "Blonde", artist: "Frank Ocean"),
            Song(id: "2", title: "Hyperballad", album: "Post", artist: "Björk"),
            Song(id: "3", title: "Pink + White", album: "Blonde", artist: "Frank Ocean"),
        ]
        #expect(LibraryBrowse.songs(songs, filter: "blonde").map(\.id) == ["1", "3"])
        #expect(LibraryBrowse.songs(songs, filter: "bjork post").map(\.id) == ["2"])
        #expect(LibraryBrowse.songs(songs, filter: "").map(\.id) == ["1", "2", "3"])
    }
}
