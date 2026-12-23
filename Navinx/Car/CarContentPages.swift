import AppCore
import Foundation
import SharedKit
import SubsonicKit

// The car's content (C71 part B) as pure functions: plain values in, a page out, so the tests need no
// server, no player and no window. `CarContentModel` gathers the values, keeps the lists and plays.
// No `import CarPlay` here: the screens draw these pages.

/// How the car orders the playlists (D385): the phone's Library sort and this device's playlist plays.
/// Recently played with no plays (`init()`) is Recents' order.
nonisolated struct CarPlaylistOrder: Equatable, Sendable {
    var sort: LibrarySort = .recentlyPlayed
    var plays: [String: Date] = [:]
}

/// A page's songs, kept for "from this song on" (`CarPlayCommand.songs`): one list per part of the page
/// (Home has one per song section); a row's index counts through the parts in order.
nonisolated struct CarContentSongs: Hashable, Sendable {
    var parts: [[Song]]

    init(_ songs: [Song]) { parts = [songs] }
    init(parts: [[Song]]) { self.parts = parts }

    var isEmpty: Bool { parts.allSatisfy(\.isEmpty) }

    /// The part holding `index` and the place in it: the list a tap plays, from that song.
    func locate(_ index: Int) -> (songs: [Song], index: Int)? {
        guard index >= 0 else { return nil }
        var left = index
        for part in parts {
            if left < part.count { return (part, left) }
            left -= part.count
        }
        return nil
    }
}

/// A page and the songs it was built from (nil: a page of rows that open, or that play by request).
nonisolated struct CarContentBuilt: Sendable {
    var page: CarPage
    var songs: CarContentSongs?
}

/// What the downloads hold, as `DownloadModel` has it (offline, the pages are built from this alone).
nonisolated struct CarContentDownloads: Sendable {
    var songIDs: Set<String> = []
    /// Every downloaded song (`offlineSongs`).
    var songs: [Song] = []
    /// Every album with a downloaded song, by name (`downloadedAlbums`).
    var albums: [Album] = []
    var songsByAlbum: [String: [Song]] = [:]
    /// The downloaded playlists as saved, with their songs (`downloadedPlaylists`).
    var playlists: [Playlist] = []

    func isDownloaded(_ songID: String) -> Bool { songIDs.contains(songID) }
    func playlist(id: String) -> Playlist? { playlists.first { $0.id == id } }

    func allDownloaded(_ songs: [Song]) -> Bool {
        !songs.isEmpty && songs.allSatisfy { songIDs.contains($0.id) }
    }

    /// The downloaded playlists that have a song to play.
    var playablePlaylists: [Playlist] {
        playlists.filter { ($0.songs ?? []).contains { songIDs.contains($0.id) } }
    }

    /// One artist per artist of a downloaded song, by name (as `DownloadModel.offlineSnapshot`).
    var artists: [Artist] {
        var found: [String: Artist] = [:]
        for song in songs {
            guard let id = song.artistID, !id.isEmpty, found[id] == nil else { continue }
            found[id] = Artist(id: id, name: song.artist ?? "Unknown Artist")
        }
        return found.values.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }
}

/// The library the pages read: the saved snapshot (`LibraryCache`), or with none, the server's lists.
nonisolated struct CarContentLibrary: Sendable {
    var albums: [Album] = []
    var latestAlbums: [Album] = []
    var artists: [Artist] = []
    var playlists: [Playlist] = []
    var songs: [Song] = []
    /// With no saved copy: the random songs Home's rows work from, as `LibraryModel.randomSongs`.
    var randomSongs: [Song] = []

    init(
        albums: [Album] = [], latestAlbums: [Album] = [], artists: [Artist] = [], playlists: [Playlist] = [],
        songs: [Song] = [], randomSongs: [Song] = []
    ) {
        self.albums = albums
        self.latestAlbums = latestAlbums
        self.artists = artists
        self.playlists = playlists
        self.songs = songs
        self.randomSongs = randomSongs
    }

    init(_ snapshot: LibrarySnapshot) {
        self.init(
            albums: LibraryMatching.unique(snapshot.allAlbums + snapshot.latestAlbums),
            latestAlbums: snapshot.latestAlbums,
            artists: snapshot.artists,
            playlists: snapshot.playlists,
            songs: snapshot.allSongs
        )
    }

    /// The songs recommendations work from, as Home's: the full library once it's synced.
    var feedSongs: [Song] { songs.isEmpty ? randomSongs : songs }
}

/// What Home is built from.
nonisolated struct CarHomeInput: Sendable {
    var library = CarContentLibrary()
    var feed = HomeFeed()
    /// C11's switch: the favourite playlists' rows on Home.
    var showsPinned = false
    /// Online, the favourite playlists' rows with their songs (`PinnedPlaylistsModel.homeRows`).
    var pinned: [Playlist] = []
    /// The favourite playlists (offline, their rows come from the downloads).
    var pinnedIDs: Set<String> = []
}

nonisolated enum CarContentPages {
    // MARK: The tabs (D237)

    static let tabs: [CarTab] = [
        CarTab(id: "home", title: "Home", symbol: "music.note.house", destination: .home),
        CarTab(id: "new", title: "New", symbol: "square.grid.2x2", destination: .new),
        CarTab(id: "playlists", title: "Playlists", symbol: "music.note.list", destination: .playlists),
        CarTab(id: "library", title: "Library", symbol: "rectangle.stack", destination: .library),
    ]

    /// Limits that cut nothing: a list built again only to be played.
    static let unlimited = CarLimits(items: .max, sections: .max, screensLeft: 1)

    // MARK: Opening, or playing when no screen is left

    /// A row that leads to `destination`: it opens, or with no screen left under this one, plays.
    static func action(_ destination: CarDestination, limits: CarLimits) -> CarAction {
        limits.screensLeft > 0 ? .open(destination) : .play(playInstead(destination))
    }

    /// What a row plays instead of opening: an album, artist or playlist as Siri plays it (Play), the
    /// rest the songs of the page it would have opened, from the first.
    static func playInstead(_ destination: CarDestination) -> CarPlayCommand {
        switch destination {
        case .album(let id): .request(.album(id: id, shuffle: false))
        case .artist(let id): .request(.artist(id: id, shuffle: false))
        case .playlist(let id): .request(.playlist(id: id, shuffle: false))
        case .favorites: .request(.favorites(shuffle: false))
        default: .songs(of: destination, startAt: 0)
        }
    }

    // MARK: Rows

    static func cover(_ id: String?) -> CarCover? {
        guard let id, !id.isEmpty else { return nil }
        return CarCover(id: id)
    }

    static func albumRow(_ album: Album, id: String? = nil, subtitle: String?, limits: CarLimits) -> CarRow {
        let cover = cover(album.coverArt)
        return CarRow(
            id: id ?? "album-\(album.id)", title: album.name, subtitle: subtitle, cover: cover,
            symbol: cover == nil ? "square.stack" : nil, action: action(.album(id: album.id), limits: limits)
        )
    }

    static func playlistRow(_ playlist: Playlist, id: String? = nil, subtitle: String?, limits: CarLimits) -> CarRow {
        let cover = cover(playlist.coverArt)
        return CarRow(
            id: id ?? "playlist-\(playlist.id)", title: playlist.name, subtitle: subtitle, cover: cover,
            symbol: cover == nil ? "music.note.list" : nil, action: action(.playlist(id: playlist.id), limits: limits)
        )
    }

    static func artistRow(_ artist: Artist, id: String? = nil, subtitle: String? = nil, limits: CarLimits) -> CarRow {
        // The artist's artwork as the app's (`Artist.artworkReference`, which is the main actor's).
        let cover = cover(artist.coverArt ?? artist.artistImageURL ?? (artist.id.isEmpty ? nil : "ar-\(artist.id)"))
        return CarRow(
            id: id ?? "artist-\(artist.listKey)", title: artist.name, subtitle: subtitle, cover: cover,
            symbol: cover == nil ? "music.mic" : nil, action: action(.artist(id: artist.id), limits: limits)
        )
    }

    /// A song that plays `list` (the page's songs) from `index`.
    static func songRow(_ song: Song, id: String, list: CarDestination, index: Int, currentSongID: String?) -> CarRow {
        let cover = cover(song.coverArt)
        return CarRow(
            id: id, title: song.title, subtitle: song.artist, cover: cover, symbol: cover == nil ? "music.note" : nil,
            action: .play(.songs(of: list, startAt: index)), isCurrentSong: song.id == currentSongID,
            songID: song.id
        )
    }

    /// "Play" ("Play All" on Liked Songs, as the phone's) and "Shuffle", as Siri plays them.
    static func playAndShuffle(playTitle: String = "Play", _ request: (Bool) -> PlayRequest) -> [CarRow] {
        [
            CarRow(id: "play", title: playTitle, symbol: "play.fill", action: .play(.request(request(false)))),
            CarRow(id: "shuffle", title: "Shuffle", symbol: "shuffle", action: .play(.request(request(true)))),
        ]
    }

    // MARK: Cutting to the car's limits

    /// Sections and rows past the car's limits dropped, the first ones kept; a page left with no row
    /// keeps its text.
    static func cut(_ page: CarPage, to limits: CarLimits) -> CarPage {
        var page = page
        var left = max(limits.items, 0)
        page.sections = page.sections.prefix(max(limits.sections, 0)).map { section in
            var section = section
            section.rows = Array(section.rows.prefix(left))
            left -= section.rows.count
            return section
        }.filter { !$0.rows.isEmpty }
        return page
    }

    // MARK: Home

    /// The app's Home in the app's order (`HomeView.sections`), each section capped at the app's own
    /// count and at an even share of the car's rows: the favourite playlists (behind C11's switch),
    /// "Jump back in", "Made For You", "Listen Again", "Your Top Hits", "Your Playlists", the first four
    /// mixes, "Artists You Love". Offline, only what's downloaded, as the phone's (`OfflineLogic.home`).
    static func home(
        _ input: CarHomeInput, isOffline: Bool, downloads: CarContentDownloads, limits: CarLimits, currentSongID: String?
    ) -> CarContentBuilt {
        var latest = input.library.latestAlbums
        var playlists = input.library.playlists
        var artists = input.library.artists
        var feed = input.feed
        var pinned = input.showsPinned ? input.pinned : []
        if isOffline {
            // As the phone's offline library: the saved lists with the downloads added (`initializeOffline`).
            if latest.isEmpty { latest = Array(downloads.albums.prefix(20)) }
            playlists = LibraryMatching.unique(playlists + downloads.playlists)
            artists = LibraryModel.mergeArtists(artists, downloads.artists)
            let shown = OfflineLogic.home(
                latestAlbums: latest, playlists: playlists, feed: feed, downloadedIDs: downloads.songIDs,
                downloadedAlbumIDs: Set(downloads.songsByAlbum.keys),
                isPlaylistDownloaded: { downloads.allDownloaded(downloads.playlist(id: $0.id)?.songs ?? []) }
            )
            latest = shown.latestAlbums
            playlists = shown.playlists
            feed = shown.feed
            pinned = input.showsPinned
                ? playlists.filter { input.pinnedIDs.contains($0.id) }.compactMap { downloads.playlist(id: $0.id) }
                : []
        }

        var drafts: [(title: String, cap: Int, rows: (Int) -> [CarRow])] = []
        var parts: [[Song]] = []
        func songs(_ title: String, _ songs: [Song]) {
            guard !songs.isEmpty else { return }
            let start = parts.reduce(0) { $0 + $1.count }
            let section = drafts.count
            parts.append(songs)
            drafts.append((title, 12, { cap in
                songs.prefix(cap).enumerated().map { offset, song in
                    songRow(song, id: "s\(section)-\(offset)", list: .home, index: start + offset, currentSongID: currentSongID)
                }
            }))
        }

        for playlist in pinned { songs(playlist.name, playlist.songs ?? []) }
        if !latest.isEmpty {
            let section = drafts.count
            drafts.append(("Jump back in", 12, { cap in
                latest.prefix(cap).map { albumRow($0, id: "s\(section)-\($0.id)", subtitle: $0.artist, limits: limits) }
            }))
        }
        songs("Made For You", feed.personalized)
        songs("Listen Again", feed.replayPicks)
        songs("Your Top Hits", feed.heavyRotation)
        if !playlists.isEmpty {
            let section = drafts.count
            // "Playlist • Musly" in Flutter (D35).
            drafts.append(("Your Playlists", 12, { cap in
                playlists.prefix(cap).map {
                    playlistRow($0, id: "s\(section)-\($0.id)", subtitle: "Playlist • Navinx", limits: limits)
                }
            }))
        }
        for mix in feed.mixes.prefix(4) { songs(mix.name, mix.songs) }
        if !artists.isEmpty {
            let section = drafts.count
            drafts.append(("Artists You Love", 10, { cap in
                artists.prefix(cap).map { artistRow($0, id: "s\(section)-\($0.listKey)", subtitle: "Artist", limits: limits) }
            }))
        }

        let shownCount = min(drafts.count, max(limits.sections, 1))
        let share = max(1, limits.items / max(shownCount, 1))
        let sections = drafts.prefix(shownCount).map { CarSection(title: $0.title, rows: $0.rows(min($0.cap, share))) }
        let page = CarPage(title: "Home", sections: sections, emptyText: sections.isEmpty ? "Nothing to show yet" : nil)
        return CarContentBuilt(page: cut(page, to: limits), songs: CarContentSongs(parts: parts))
    }

    // MARK: New

    /// New's five sections in the app's order, with their own texts (`NewView`).
    nonisolated struct NewShelf: Sendable {
        var title: String
        var symbol: String
        var emptyText: String
        var errorText = "Error loading albums"
        var isSongs = false
    }

    static let newSections: [NewShelf] = [
        NewShelf(title: "Featured", symbol: "music.note.square.stack",
                   emptyText: "Albums you add to your server will be featured here."),
        NewShelf(title: "Fresh From Artists You Play", symbol: "person.2",
                   emptyText: "Play more music and new albums from your favorite artists will show up here."),
        NewShelf(title: "Rediscover", symbol: "heart",
                   emptyText: "Star albums you love. When you haven't played them for a while, they'll come back here."),
        NewShelf(title: "Recently Added", symbol: "sparkles", emptyText: "Nothing new on your server yet."),
        NewShelf(title: "Mix For You", symbol: "shuffle", emptyText: "Add some music to your server to get a mix.",
                   errorText: "Error loading songs", isSongs: true),
    ]

    static let newNeedsServer = "New needs your server"

    /// Each section a row that opens it; offline, the app's text.
    static func new(isOnline: Bool, limits: CarLimits) -> CarPage {
        guard isOnline else { return CarPage(title: "New", sections: [], emptyText: newNeedsServer) }
        let rows = newSections.map {
            CarRow(id: "new-\($0.title)", title: $0.title, symbol: $0.symbol, action: action(.newSection($0.title), limits: limits))
        }
        return cut(CarPage(title: "New", sections: [CarSection(rows: rows)]), to: limits)
    }

    /// One of New's sections: its albums (rows that open), or the mix's songs. Nil and nil: it failed.
    static func newSection(
        _ title: String, albums: [Album]?, songs: [Song]?, limits: CarLimits, currentSongID: String?
    ) -> CarContentBuilt {
        guard let section = newSections.first(where: { $0.title == title }) else {
            return CarContentBuilt(page: CarPage(title: title, sections: [], emptyText: "Nothing to show yet"))
        }
        if section.isSongs {
            guard let songs else {
                return CarContentBuilt(page: CarPage(title: title, sections: [], emptyText: section.errorText, isFailure: true))
            }
            let rows = songs.enumerated().map { index, song in
                songRow(song, id: "song-\(index)", list: .newSection(title), index: index, currentSongID: currentSongID)
            }
            let page = CarPage(title: title, sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                               emptyText: rows.isEmpty ? section.emptyText : nil)
            return CarContentBuilt(page: cut(page, to: limits), songs: CarContentSongs(songs))
        }
        guard let albums else {
            return CarContentBuilt(page: CarPage(title: title, sections: [], emptyText: section.errorText, isFailure: true))
        }
        // Fresh From Artists' cards say the artist and the year; the others the artist.
        let isFresh = title == "Fresh From Artists You Play"
        let rows = albums.map {
            albumRow($0, subtitle: isFresh ? NewFeed.artistAndYear($0) : $0.artist, limits: limits)
        }
        let page = CarPage(title: title, sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                           emptyText: rows.isEmpty ? section.emptyText : nil)
        return CarContentBuilt(page: cut(page, to: limits))
    }

    // MARK: Library and Playlists (D210, D239)

    /// The phone's Library rows (`LibraryEntries`, in the phone's sort, D385): Liked Songs, Downloaded Songs,
    /// then "Albums" and "Artists" (D239), then the playlists. Albums and Artists come before the playlists, so
    /// a long list of playlists can't push them past the car's limit.
    static func library(playlists: [Playlist], downloadedCount: Int, order: CarPlaylistOrder = .init(), limits: CarLimits) -> CarPage {
        let entries = LibraryEntries.build(
            sort: order.sort, source: .init(playlists: playlists, downloadedCount: downloadedCount, plays: order.plays)
        )
        var rows: [CarRow] = []
        for entry in entries {
            switch entry.kind {
            case .heartedSongs:
                rows.append(CarRow(id: entry.id, title: entry.title, subtitle: entry.subtitle, symbol: "heart.fill",
                                   action: action(.favorites, limits: limits)))
            case .offlineSongs:
                rows.append(CarRow(id: entry.id, title: entry.title, subtitle: entry.subtitle,
                                   symbol: "arrow.down.circle.fill", action: action(.downloads, limits: limits)))
                rows.append(CarRow(id: "albums", title: "Albums", symbol: "square.stack",
                                   action: action(.albums(letter: nil), limits: limits)))
                rows.append(CarRow(id: "artists", title: "Artists", symbol: "music.mic",
                                   action: action(.artists(letter: nil), limits: limits)))
            case .playlist(let playlist):
                rows.append(playlistRow(playlist, id: entry.id, subtitle: entry.subtitle, limits: limits))
            }
        }
        return cut(CarPage(title: "Library", sections: [CarSection(rows: rows)]), to: limits)
    }

    /// The playlists alone, as the Library lists them.
    static func playlists(_ playlists: [Playlist], order: CarPlaylistOrder = .init(), limits: CarLimits) -> CarPage {
        let source = LibraryEntries.Source(playlists: playlists, plays: order.plays)
        let rows = LibraryEntries.build(sort: order.sort, source: source).compactMap { entry -> CarRow? in
            guard case .playlist(let playlist) = entry.kind else { return nil }
            return playlistRow(playlist, id: entry.id, subtitle: entry.subtitle, limits: limits)
        }
        let page = CarPage(title: "Playlists", sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                           emptyText: rows.isEmpty ? "No playlists found" : nil)
        return cut(page, to: limits)
    }

    /// Offline, the playlists with a downloaded song.
    static func offlinePlaylists(_ downloads: CarContentDownloads) -> [Playlist] { downloads.playablePlaylists }

    // MARK: Albums and Artists, with the A–Z step past the car's limit

    /// "A" to "Z" for names starting with a letter (accents and case ignored), "#" for the rest.
    static func letter(of name: String) -> String {
        guard let first = LibraryMatching.fold(name).first, first.isASCII, first.isLetter else { return "#" }
        return first.uppercased()
    }

    /// The letters `names` start with, A to Z then "#", each with how many.
    static func letters(_ names: [String]) -> [(letter: String, count: Int)] {
        var counts: [String: Int] = [:]
        for name in names { counts[letter(of: name), default: 0] += 1 }
        return counts.keys.sorted { a, b in
            if a == "#" || b == "#" { return b == "#" && a != "#" }
            return a < b
        }.map { ($0, counts[$0] ?? 0) }
    }

    /// By name, case and accents ignored; the same name keeps its order.
    static func byName<Item>(_ items: [Item], name: (Item) -> String) -> [Item] {
        items.enumerated()
            .map { (item: $0.element, offset: $0.offset, key: LibraryMatching.fold(name($0.element))) }
            .sorted { ($0.key, $0.offset) < ($1.key, $1.offset) }
            .map(\.item)
    }

    /// The whole list, a letter's part of it, or past the car's limit, its letters (each opens its part).
    private static func lettered<Item>(
        _ items: [Item], name: (Item) -> String, letter: String?, noun: String, limits: CarLimits,
        open: (String) -> CarDestination, row: (Item) -> CarRow
    ) -> [CarRow] {
        let sorted = byName(items, name: name)
        if let letter { return sorted.filter { Self.letter(of: name($0)) == letter }.map(row) }
        guard sorted.count > limits.items else { return sorted.map(row) }
        return letters(sorted.map(name)).map { letter, count in
            CarRow(id: "letter-\(letter)", title: letter, subtitle: CountText.of(count, noun),
                   action: action(open(letter), limits: limits))
        }
    }

    static func albums(_ albums: [Album], letter: String?, limits: CarLimits) -> CarPage {
        let rows = lettered(
            albums, name: \.name, letter: letter, noun: "album", limits: limits, open: { .albums(letter: $0) },
            row: { albumRow($0, subtitle: $0.artist, limits: limits) }
        )
        let page = CarPage(title: letter.map { "Albums · \($0)" } ?? "Albums",
                           sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                           emptyText: rows.isEmpty ? "No albums found" : nil)
        return cut(page, to: limits)
    }

    static func artists(_ artists: [Artist], letter: String?, limits: CarLimits) -> CarPage {
        // A combined name ("Simon & Garfunkel") is one artist per name, sharing the entry's ID.
        var seen = Set<String>()
        let unique = artists.filter { seen.insert($0.listKey).inserted }
        let rows = lettered(
            unique, name: \.name, letter: letter, noun: "artist", limits: limits, open: { .artists(letter: $0) },
            row: { artistRow($0, limits: limits) }
        )
        let page = CarPage(title: letter.map { "Artists · \($0)" } ?? "Artists",
                           sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                           emptyText: rows.isEmpty ? "No artists found" : nil)
        return cut(page, to: limits)
    }

    // MARK: Songs pages: an album, a playlist, Liked Songs, Downloaded Songs (D238)

    /// "Play" and "Shuffle" first (when `request` is given and there are songs), then the songs, each
    /// playing the list from itself.
    static func songs(
        title: String, songs: [Song], list: CarDestination, playTitle: String = "Play",
        request: ((Bool) -> PlayRequest)?, emptyText: String, limits: CarLimits, currentSongID: String?
    ) -> CarContentBuilt {
        guard !songs.isEmpty else {
            return CarContentBuilt(page: CarPage(title: title, sections: [], emptyText: emptyText), songs: CarContentSongs([]))
        }
        var sections: [CarSection] = []
        if let request { sections.append(CarSection(rows: playAndShuffle(playTitle: playTitle, request))) }
        sections.append(CarSection(rows: songs.enumerated().map { index, song in
            songRow(song, id: "song-\(index)", list: list, index: index, currentSongID: currentSongID)
        }))
        return CarContentBuilt(page: cut(CarPage(title: title, sections: sections), to: limits), songs: CarContentSongs(songs))
    }

    // MARK: An artist

    /// "Play" (the top songs, as the artist page's) when there's something to play, then the albums as
    /// the artist page sorts them: "Albums", "EPs", "Singles".
    static func artist(id: String, name: String, albums: [Album], canPlay: Bool, limits: CarLimits) -> CarPage {
        var sections: [CarSection] = []
        if canPlay {
            sections.append(CarSection(rows: [
                CarRow(id: "play", title: "Play", symbol: "play.fill", action: .play(.request(.artist(id: id, shuffle: false)))),
            ]))
        }
        let parts = DetailLogic.sections(albums)
        for (title, part) in [("Albums", parts.albums), ("EPs", parts.eps), ("Singles", parts.singles)] where !part.isEmpty {
            sections.append(CarSection(title: title, rows: part.map {
                albumRow($0, subtitle: $0.year.map(String.init), limits: limits)
            }))
        }
        let page = CarPage(title: name, sections: sections, emptyText: sections.isEmpty ? "Artist not found" : nil)
        return cut(page, to: limits)
    }

    // MARK: Up Next

    /// The queue from the playing song on (marked), each row jumping there.
    static func queue(_ songs: [Song], currentIndex: Int, limits: CarLimits) -> CarPage {
        let start = songs.indices.contains(currentIndex) ? currentIndex : 0
        let rows = songs.indices.dropFirst(start).map { index in
            let song = songs[index]
            let cover = cover(song.coverArt)
            return CarRow(id: "queue-\(index)", title: song.title, subtitle: song.artist, cover: cover,
                          symbol: cover == nil ? "music.note" : nil, action: .play(.queue(index: index)),
                          isCurrentSong: index == currentIndex)
        }
        let page = CarPage(title: "Up Next", sections: rows.isEmpty ? [] : [CarSection(rows: rows)],
                           emptyText: rows.isEmpty ? "No songs in queue" : nil)
        return cut(page, to: limits)
    }

    // MARK: The songs of a list of albums or artists (a row that plays instead of opening one)

    /// The songs of `albums`, in their order, each album's by track.
    static func songs(ofAlbums albums: [Album], from songs: [Song]) -> [Song] {
        let byAlbum = Dictionary(grouping: songs) { $0.albumID ?? "" }
        return albums.flatMap { OfflineLogic.sortedTracks(byAlbum[$0.id] ?? []) }
    }

    static func songs(ofArtists artistIDs: Set<String>, from songs: [Song]) -> [Song] {
        songs.filter { $0.artistID.map(artistIDs.contains) ?? false }
    }

    /// The check's D3 for a tap with the server out of reach: offline mode only when the list it plays
    /// (the part of the page's songs holding `startAt`) has a downloaded song.
    static func playsOffline(_ songs: CarContentSongs?, startAt: Int, isDownloaded: (String) -> Bool) -> Bool {
        songs?.locate(startAt)?.songs.contains { isDownloaded($0.id) } ?? false
    }

    /// Now Playing's album line: the playing song's album, when it can be opened now: online, or offline
    /// with a song of it downloaded (its page then lists those).
    static func album(of song: Song?, isOnline: Bool, hasDownloads: (String) -> Bool) -> CarDestination? {
        guard let id = song?.albumID, !id.isEmpty, isOnline || hasDownloads(id) else { return nil }
        return .album(id: id)
    }

    /// Offline, only what can play; the tapped song keeps its place (`OfflineLogic.playable`).
    static func playable(_ list: (songs: [Song], index: Int), isOffline: Bool, isDownloaded: (String) -> Bool)
        -> (songs: [Song], index: Int)? {
        guard isOffline else { return list.songs.isEmpty ? nil : list }
        let kept = OfflineLogic.playable(list.songs, tapped: list.index, isDownloaded: isDownloaded)
        guard !kept.songs.isEmpty else { return nil }
        return (kept.songs, kept.index ?? 0)
    }
}
