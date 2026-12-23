@testable import AppCore
import Foundation
import SharedKit
import SubsonicKit
import Testing
@testable import Navinx

// C71 part B: the car's pages, built from plain values (no server, no player, no window).

private func song(_ id: String, album: String? = nil, artist: String? = nil, track: Int? = nil) -> Song {
    var song = Song(id: id, title: "Song \(id)")
    song.albumID = album
    song.artistID = artist
    song.artist = artist.map { "Artist \($0)" }
    song.track = track
    song.coverArt = album
    return song
}

private func album(_ id: String, name: String? = nil, artist: String? = nil, songs: Int? = nil) -> Album {
    Album(id: id, name: name ?? "Album \(id)", artist: artist.map { "Artist \($0)" }, artistID: artist, coverArt: id,
          songCount: songs)
}

private func playlist(_ id: String, changed: TimeInterval = 0, songs: [Song]? = nil) -> Playlist {
    Playlist(id: id, name: "Playlist \(id)", songCount: songs?.count ?? 3, changed: Date(timeIntervalSince1970: changed),
             songs: songs)
}

private let roomy = CarLimits(items: 500, sections: 20, screensLeft: 3)

private extension CarPage {
    var rows: [CarRow] { sections.flatMap(\.rows) }
    var titles: [String?] { sections.map(\.title) }
}

@Suite("Car content")
struct CarContentTests {
    // MARK: Library and Playlists

    @Test func libraryListsLikedDownloadedAlbumsArtistsThenPlaylists() {
        let page = CarContentPages.library(
            playlists: [playlist("old", changed: 10), playlist("new", changed: 20)], downloadedCount: 3, limits: roomy
        )
        #expect(page.rows.map(\.title) == [
            "Liked Songs", "Downloaded Songs", "Albums", "Artists", "Playlist new", "Playlist old",
        ])
        #expect(page.rows[1].subtitle == "3 songs saved offline")
        #expect(page.rows[0].action == .open(.favorites))
        #expect(page.rows[2].action == .open(.albums(letter: nil)))
        #expect(page.rows[3].action == .open(.artists(letter: nil)))
        #expect(page.rows[4].action == .open(.playlist(id: "new")))
        #expect(page.rows[4].subtitle == "Playlist • 3 songs")
    }

    @Test func theCarsPlaylistsFollowThePhonesSortAndPlays() {
        let lists = [playlist("old", changed: 10), playlist("new", changed: 20), playlist("played", changed: 5)]
        let played = CarPlaylistOrder(sort: .recentlyPlayed, plays: ["played": Date(timeIntervalSince1970: 1)])
        #expect(CarContentPages.playlists(lists, order: played, limits: roomy).rows.map(\.title)
            == ["Playlist played", "Playlist new", "Playlist old"])
        #expect(CarContentPages.library(playlists: lists, downloadedCount: 0, order: played, limits: roomy).rows.suffix(3).map(\.title)
            == ["Playlist played", "Playlist new", "Playlist old"])
        let alphabetical = CarPlaylistOrder(sort: .alphabetical, plays: played.plays)
        #expect(CarContentPages.playlists(lists, order: alphabetical, limits: roomy).rows.map(\.title)
            == ["Playlist new", "Playlist old", "Playlist played"])
    }

    @Test func libraryCutToTheCarKeepsAlbumsAndArtists() {
        let many = (0..<30).map { playlist("p\($0)", changed: TimeInterval($0)) }
        let page = CarContentPages.library(playlists: many, downloadedCount: 0, limits: CarLimits(items: 6, sections: 5, screensLeft: 3))
        #expect(page.rows.count == 6)
        #expect(page.rows.prefix(4).map(\.title) == ["Liked Songs", "Downloaded Songs", "Albums", "Artists"])
    }

    @Test func offlinePlaylistsAreTheOnesWithADownloadedSong() {
        let downloads = CarContentDownloads(
            songIDs: ["a"], songs: [song("a")],
            playlists: [playlist("has", songs: [song("a"), song("b")]), playlist("none", songs: [song("c")])]
        )
        #expect(CarContentPages.offlinePlaylists(downloads).map(\.id) == ["has"])
        let page = CarContentPages.playlists([], limits: roomy)
        #expect(page.sections.isEmpty)
        #expect(page.emptyText == "No playlists found")
    }

    // MARK: Home

    private func homeInput() -> CarHomeInput {
        var feed = HomeFeed()
        feed.personalized = (0..<20).map { song("made\($0)") }
        feed.replayPicks = [song("again0"), song("again1"), song("again2")]
        feed.heavyRotation = [song("top0")]
        feed.mixes = (0..<6).map { SongMix(name: "Mix \($0)", songs: [song("mix\($0)")]) }
        let pinnedList = playlist("pinned", songs: [song("pin0"), song("pin1")])
        return CarHomeInput(
            library: CarContentLibrary(
                latestAlbums: [album("recent")], artists: [Artist(id: "r", name: "Artist r")],
                playlists: [playlist("p1"), pinnedList]
            ),
            feed: feed, showsPinned: true, pinned: [pinnedList], pinnedIDs: ["pinned"]
        )
    }

    @Test func homeIsTheAppsSectionsInTheAppsOrder() {
        let built = CarContentPages.home(homeInput(), isOffline: false, downloads: .init(), limits: roomy, currentSongID: "again1")
        #expect(built.page.titles == [
            "Playlist pinned", "Jump back in", "Made For You", "Listen Again", "Your Top Hits", "Your Playlists",
            "Mix 0", "Mix 1", "Mix 2", "Mix 3", "Artists You Love",
        ])
        // The app's own caps: 12 songs a section.
        #expect(built.page.sections[2].rows.count == 12)
        #expect(built.page.sections[1].rows.first?.action == .open(.album(id: "recent")))
        #expect(built.page.sections[5].rows.first?.subtitle == "Playlist • Navinx")
        #expect(built.page.sections[10].rows.first?.action == .open(.artist(id: "r")))
        #expect(built.page.rows.filter(\.isCurrentSong).map(\.title) == ["Song again1"])
    }

    @Test func homeSongPlaysItsSectionFromThatSong() throws {
        let built = CarContentPages.home(homeInput(), isOffline: false, downloads: .init(), limits: roomy, currentSongID: nil)
        let row = built.page.sections[3].rows[2]
        guard case .play(.songs(of: .home, startAt: let index)) = row.action else {
            Issue.record("not a song of Home")
            return
        }
        let list = try #require(built.songs?.locate(index))
        #expect(list.songs.map(\.id) == ["again0", "again1", "again2"])
        #expect(list.index == 2)
    }

    @Test func homeSharesTheCarsRowsAmongItsSections() {
        let built = CarContentPages.home(
            homeInput(), isOffline: false, downloads: .init(), limits: CarLimits(items: 12, sections: 4, screensLeft: 3),
            currentSongID: nil
        )
        #expect(built.page.titles == ["Playlist pinned", "Jump back in", "Made For You", "Listen Again"])
        #expect(built.page.sections.map(\.rows.count) == [2, 1, 3, 3])
    }

    @Test func homeOfflineKeepsOnlyWhatIsDownloaded() {
        let downloads = CarContentDownloads(
            songIDs: ["again1", "pin0", "pin1"], songs: [song("again1"), song("pin0"), song("pin1")],
            songsByAlbum: [:],
            playlists: [playlist("pinned", songs: [song("pin0"), song("pin1")])]
        )
        let built = CarContentPages.home(homeInput(), isOffline: true, downloads: downloads, limits: roomy, currentSongID: nil)
        #expect(built.page.titles == ["Playlist pinned", "Listen Again", "Your Playlists", "Artists You Love"])
        #expect(built.page.sections[1].rows.map(\.title) == ["Song again1"])
        #expect(built.page.sections[2].rows.map(\.title) == ["Playlist pinned"])
    }

    @Test func homeWithNothingLearnedSaysSo() {
        let built = CarContentPages.home(CarHomeInput(), isOffline: false, downloads: .init(), limits: roomy, currentSongID: nil)
        #expect(built.page.sections.isEmpty)
        #expect(built.page.emptyText == "Nothing to show yet")
    }

    // MARK: New

    @Test func newIsItsFiveSectionsOrItsOfflineText() {
        let online = CarContentPages.new(isOnline: true, limits: roomy)
        #expect(online.rows.map(\.title) == [
            "Featured", "Fresh From Artists You Play", "Rediscover", "Recently Added", "Mix For You",
        ])
        #expect(online.rows[4].action == .open(.newSection("Mix For You")))
        let offline = CarContentPages.new(isOnline: false, limits: roomy)
        #expect(offline.sections.isEmpty)
        #expect(offline.emptyText == "New needs your server")
    }

    @Test func newSectionsShowTheirAlbumsSongsEmptyAndErrorTexts() throws {
        let mix = CarContentPages.newSection("Mix For You", albums: nil, songs: [song("m0"), song("m1")], limits: roomy, currentSongID: nil)
        #expect(mix.page.rows.last?.action == .play(.songs(of: .newSection("Mix For You"), startAt: 1)))
        #expect(try #require(mix.songs?.locate(1)).songs.map(\.id) == ["m0", "m1"])
        let empty = CarContentPages.newSection("Recently Added", albums: [], songs: nil, limits: roomy, currentSongID: nil)
        #expect(empty.page.emptyText == "Nothing new on your server yet.")
        let failed = CarContentPages.newSection("Featured", albums: nil, songs: nil, limits: roomy, currentSongID: nil)
        #expect(failed.page.emptyText == "Error loading albums")
        let featured = CarContentPages.newSection("Featured", albums: [album("f", artist: "x")], songs: nil, limits: roomy, currentSongID: nil)
        #expect(featured.page.rows.map(\.subtitle) == ["Artist x"])
    }

    // MARK: Albums and Artists, and the A–Z step

    @Test func albumsShowAllWhenTheyFit() {
        let page = CarContentPages.albums([album("2", name: "beta"), album("1", name: "Alpha")], letter: nil, limits: roomy)
        #expect(page.title == "Albums")
        #expect(page.rows.map(\.title) == ["Alpha", "beta"])
    }

    @Test func albumsPastTheLimitStepThroughTheirLetters() {
        let names = ["Alpha", "apple", "Beta", "Édith", "42nd Street", "Zebra"]
        let albums = names.enumerated().map { album("\($0.offset)", name: $0.element) }
        let limits = CarLimits(items: 4, sections: 5, screensLeft: 2)
        let page = CarContentPages.albums(albums, letter: nil, limits: limits)
        #expect(page.rows.map(\.title) == ["A", "B", "E", "Z"])
        #expect(page.rows.first?.subtitle == "2 albums")
        #expect(page.rows.first?.action == .open(.albums(letter: "A")))
        let roomier = CarContentPages.albums(albums, letter: nil, limits: CarLimits(items: 5, sections: 5, screensLeft: 2))
        #expect(roomier.rows.map(\.title) == ["A", "B", "E", "Z", "#"])
        #expect(roomier.rows.last?.subtitle == "1 album")
        let letterE = CarContentPages.albums(albums, letter: "E", limits: limits)
        #expect(letterE.title == "Albums · E")
        #expect(letterE.rows.map(\.title) == ["Édith"])
    }

    @Test func artistsAreOncePerNameWithTheirSteps() {
        let artists = [Artist(id: "1", name: "Simon"), Artist(id: "1", name: "Garfunkel"), Artist(id: "1", name: "Simon")]
        let page = CarContentPages.artists(artists, letter: nil, limits: roomy)
        #expect(page.rows.map(\.title) == ["Garfunkel", "Simon"])
        #expect(page.rows.first?.action == .open(.artist(id: "1")))
        let stepped = CarContentPages.artists(artists, letter: nil, limits: CarLimits(items: 1, sections: 1, screensLeft: 2))
        #expect(stepped.rows.map(\.title) == ["G"])
        #expect(CarContentPages.artists([], letter: nil, limits: roomy).emptyText == "No artists found")
    }

    // MARK: No screen left

    @Test func withNoScreenLeftARowPlaysInsteadOfOpening() {
        let last = CarLimits(items: 100, sections: 20, screensLeft: 0)
        let albums = CarContentPages.albums([album("a")], letter: nil, limits: last)
        #expect(albums.rows.first?.action == .play(.request(.album(id: "a", shuffle: false))))
        let library = CarContentPages.library(playlists: [playlist("p")], downloadedCount: 0, limits: last)
        #expect(library.rows.map(\.action) == [
            .play(.request(.favorites(shuffle: false))),
            .play(.songs(of: .downloads, startAt: 0)),
            .play(.songs(of: .albums(letter: nil), startAt: 0)),
            .play(.songs(of: .artists(letter: nil), startAt: 0)),
            .play(.request(.playlist(id: "p", shuffle: false))),
        ])
        let artist = CarContentPages.artist(id: "r", name: "R", albums: [album("x", songs: 10)], canPlay: true, limits: last)
        #expect(artist.rows.last?.action == .play(.request(.album(id: "x", shuffle: false))))
        let stepped = CarContentPages.albums(
            [album("a", name: "A1"), album("b", name: "B1")], letter: nil, limits: CarLimits(items: 1, sections: 1, screensLeft: 0)
        )
        #expect(stepped.rows.first?.action == .play(.songs(of: .albums(letter: "A"), startAt: 0)))
    }

    // MARK: Songs pages

    @Test func albumOpensPlayShuffleThenItsSongs() throws {
        let songs = [song("1", album: "a"), song("2", album: "a"), song("3", album: "a")]
        let built = CarContentPages.songs(
            title: "Album a", songs: songs, list: .album(id: "a"), request: { .album(id: "a", shuffle: $0) },
            emptyText: "Album not found", limits: roomy, currentSongID: "2"
        )
        #expect(built.page.rows.map(\.title) == ["Play", "Shuffle", "Song 1", "Song 2", "Song 3"])
        #expect(built.page.rows[0].action == .play(.request(.album(id: "a", shuffle: false))))
        #expect(built.page.rows[1].action == .play(.request(.album(id: "a", shuffle: true))))
        #expect(built.page.rows[3].action == .play(.songs(of: .album(id: "a"), startAt: 1)))
        #expect(built.page.rows[3].isCurrentSong)
        let list = try #require(built.songs?.locate(1))
        #expect(list.songs.map(\.id) == ["1", "2", "3"])
        #expect(list.index == 1)
        #expect(built.songs?.locate(3) == nil)
    }

    @Test func songsPagesCutAndSayWhenEmpty() {
        let songs = (0..<10).map { song("\($0)") }
        let built = CarContentPages.songs(
            title: "Liked Songs", songs: songs, list: .favorites, playTitle: "Play All",
            request: { .favorites(shuffle: $0) }, emptyText: "No favorite songs yet",
            limits: CarLimits(items: 5, sections: 5, screensLeft: 1), currentSongID: nil
        )
        #expect(built.page.rows.map(\.title) == ["Play All", "Shuffle", "Song 0", "Song 1", "Song 2"])
        // The whole list is kept: a tap plays on past what the car shows.
        #expect(built.songs?.parts.first?.count == 10)
        let empty = CarContentPages.songs(
            title: "Downloaded Songs", songs: [], list: .downloads, request: nil, emptyText: "No downloaded songs yet",
            limits: roomy, currentSongID: nil
        )
        #expect(empty.page.sections.isEmpty)
        #expect(empty.page.emptyText == "No downloaded songs yet")
    }

    @Test func offlineAListPlaysOnlyWhatIsDownloadedFromTheSameSong() throws {
        let list = [song("1"), song("2"), song("3"), song("4")]
        let downloaded: Set<String> = ["1", "3", "4"]
        let kept = try #require(CarContentPages.playable((list, 2), isOffline: true, isDownloaded: downloaded.contains))
        #expect(kept.songs.map(\.id) == ["1", "3", "4"])
        #expect(kept.index == 1)
        #expect(CarContentPages.playable((list, 2), isOffline: false, isDownloaded: { _ in false })?.songs.count == 4)
        #expect(CarContentPages.playable((list, 0), isOffline: true, isDownloaded: { _ in false }) == nil)
    }

    // MARK: An artist, Up Next

    @Test func artistIsPlayThenAlbumsEPsAndSingles() {
        let albums = [album("lp", songs: 10), album("ep", songs: 4), album("single", songs: 1)]
        let page = CarContentPages.artist(id: "r", name: "R", albums: albums, canPlay: true, limits: roomy)
        #expect(page.title == "R")
        #expect(page.titles == [nil, "Albums", "EPs", "Singles"])
        #expect(page.rows.first?.action == .play(.request(.artist(id: "r", shuffle: false))))
        let offline = CarContentPages.artist(id: "r", name: "R", albums: [], canPlay: false, limits: roomy)
        #expect(offline.emptyText == "Artist not found")
    }

    @Test func upNextRunsFromThePlayingSong() {
        let page = CarContentPages.queue([song("0"), song("1"), song("2")], currentIndex: 1, limits: roomy)
        #expect(page.title == "Up Next")
        #expect(page.rows.map(\.title) == ["Song 1", "Song 2"])
        #expect(page.rows.map(\.action) == [.play(.queue(index: 1)), .play(.queue(index: 2))])
        #expect(page.rows.map(\.isCurrentSong) == [true, false])
        #expect(CarContentPages.queue([], currentIndex: 0, limits: roomy).emptyText == "No songs in queue")
    }

    // MARK: Lists that only open, played instead

    @Test func songsOfAlbumsKeepTheAlbumsOrderAndTracks() {
        let songs = [song("b2", album: "b", track: 2), song("a1", album: "a", track: 1), song("b1", album: "b", track: 1)]
        #expect(CarContentPages.songs(ofAlbums: [album("b"), album("a")], from: songs).map(\.id) == ["b1", "b2", "a1"])
        let byArtist = [song("x", artist: "1"), song("y", artist: "2")]
        #expect(CarContentPages.songs(ofArtists: ["2"], from: byArtist).map(\.id) == ["y"])
    }

    // MARK: State

    @Test @MainActor func stateFollowsTheAccount() {
        func state(_ account: AccountModel.State, client: Bool = false, approving: Bool = false, offline: Bool = false, locked: Bool = false) -> CarState {
            CarContentModel.state(account, hasClient: client, isApproving: approving, canGoOffline: offline, wasLocked: locked)
        }
        #expect(state(.authenticated, client: true) == .ready(isOnline: true))
        #expect(state(.offlineMode) == .ready(isOnline: false))
        #expect(state(.unknown) == .connecting)
        #expect(state(.unknown, locked: true) == .locked)
        #expect(state(.authenticating) == .connecting)
        #expect(state(.serverUnreachable) == .unreachable)
        #expect(state(.serverUnreachable, offline: true) == .connecting)
        #expect(state(.unauthenticated) == .signedOut)
        #expect(state(.authenticated, client: true, approving: true) == .signedOut)
    }
}
