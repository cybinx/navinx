import Foundation

/// Where an import was read from (C75, D252). Each way in ends in an `ImportedLibrary` of this source.
public enum ImportSource: String, Sendable, Hashable, Codable, CaseIterable {
    /// The phone's own Apple Music library, read with MusicKit after the user's permission.
    case appleMusic
    /// Spotify's account-data download (a ZIP of JSON files, or its unpacked folder).
    case spotifyDataDownload
    /// Playlist CSV files, as playlist export sites give them.
    case playlistFile
    /// A sign-in to the person's Spotify account, with the server's Spotify key or one of their own.
    case spotifyAccount
}

/// One song as the source names it. Only what can help find the same song on the server: the names,
/// the length, and a standard code when the source gives one.
public struct ImportedSong: Sendable, Hashable, Codable {
    public var title: String
    /// The song's artist as the source writes it: one name, or several joined as the source joins them
    /// ("A, B", "A & B"). Empty when the source gave none (kept, so the song isn't lost).
    public var artist: String
    public var album: String?
    /// The album's own artist, when the source gives it apart from the song's.
    public var albumArtist: String?
    /// The length in seconds, when known.
    public var duration: TimeInterval?
    /// The International Standard Recording Code, when the source gives one.
    public var isrc: String?
    /// The source's own ID for the song (a Spotify URI, an Apple Music library ID), to tell the same
    /// song apart when it comes twice. Never sent anywhere.
    public var sourceID: String?

    public init(
        title: String,
        artist: String,
        album: String? = nil,
        albumArtist: String? = nil,
        duration: TimeInterval? = nil,
        isrc: String? = nil,
        sourceID: String? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.duration = duration
        self.isrc = isrc
        self.sourceID = sourceID
    }
}

/// A playlist with its songs in the source's order.
public struct ImportedPlaylist: Sendable, Hashable, Codable, Identifiable {
    /// What a playlist is brought as at the start of choosing (the owner's mapping, C75's join). The
    /// user can change it: any playlist can be added to favourites instead, or made one again.
    public enum Role: String, Sendable, Hashable, Codable {
        /// Made as a playlist on the server.
        case playlist
        /// Its songs are added to favourites instead (Apple Music's "Favorite Songs", a file's
        /// "Liked Songs"): shown as liked songs.
        case favourites
        /// Apple Music's library songs that aren't favourites: off to start; when on, made as a
        /// playlist of its own ("Apple Music Library").
        case librarySongs
    }

    /// Unique within one `ImportedLibrary` (the source's ID when it has one, else made from the file
    /// and the position), so a playlist can be chosen or left out.
    public var id: String
    public var name: String
    public var songs: [ImportedSong]
    public var role: Role

    public init(id: String, name: String, songs: [ImportedSong], role: Role = .playlist) {
        self.id = id
        self.name = name
        self.songs = songs
        self.role = role
    }

    private enum CodingKeys: String, CodingKey { case id, name, songs, role }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        songs = try container.decode([ImportedSong].self, forKey: .songs)
        role = try container.decodeIfPresent(Role.self, forKey: .role) ?? .playlist
    }
}

/// A saved album.
public struct ImportedAlbum: Sendable, Hashable, Codable {
    public var title: String
    public var artist: String
    public var sourceID: String?

    public init(title: String, artist: String, sourceID: String? = nil) {
        self.title = title
        self.artist = artist
        self.sourceID = sourceID
    }
}

/// A followed or saved artist.
public struct ImportedArtist: Sendable, Hashable, Codable {
    public var name: String
    public var sourceID: String?

    public init(name: String, sourceID: String? = nil) {
        self.name = name
        self.sourceID = sourceID
    }
}

/// What was read, from one source: kept in memory until the import is done or left.
public struct ImportedLibrary: Sendable, Hashable, Codable {
    public var source: ImportSource
    public var playlists: [ImportedPlaylist]
    /// Spotify's liked songs. Apple Music's favourites come as a playlist with the `.favourites` role
    /// ("Favorite Songs"), and its other library songs as one with `.librarySongs`.
    public var savedSongs: [ImportedSong]
    public var albums: [ImportedAlbum]
    public var artists: [ImportedArtist]
    /// Entries in the source's lists that weren't read as songs: podcast episodes, audiobooks, rows with
    /// no title. Counted so the user is told, never dropped silently.
    public var unreadItems: Int
    /// Playlists the source names but gives no songs for, by name: on Spotify, playlists the person
    /// follows but didn't make (a small Spotify app can't read their songs). Shown so none is missed.
    public var unreadPlaylists: [String]
    /// The person's own playlists the source refused or failed to give (counted, shown).
    public var playlistsFailed: Int
    /// The kinds that start switched off when choosing (Apple Music's library artists).
    public var kindsOffAtStart: Set<ImportKind>

    public init(
        source: ImportSource,
        playlists: [ImportedPlaylist] = [],
        savedSongs: [ImportedSong] = [],
        albums: [ImportedAlbum] = [],
        artists: [ImportedArtist] = [],
        unreadItems: Int = 0,
        unreadPlaylists: [String] = [],
        playlistsFailed: Int = 0,
        kindsOffAtStart: Set<ImportKind> = []
    ) {
        self.source = source
        self.playlists = playlists
        self.savedSongs = savedSongs
        self.albums = albums
        self.artists = artists
        self.unreadItems = unreadItems
        self.unreadPlaylists = unreadPlaylists
        self.playlistsFailed = playlistsFailed
        self.kindsOffAtStart = kindsOffAtStart
    }

    private enum CodingKeys: String, CodingKey {
        case source, playlists, savedSongs, albums, artists, unreadItems, unreadPlaylists, playlistsFailed, kindsOffAtStart
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(ImportSource.self, forKey: .source)
        playlists = try container.decode([ImportedPlaylist].self, forKey: .playlists)
        savedSongs = try container.decode([ImportedSong].self, forKey: .savedSongs)
        albums = try container.decode([ImportedAlbum].self, forKey: .albums)
        artists = try container.decode([ImportedArtist].self, forKey: .artists)
        unreadItems = try container.decode(Int.self, forKey: .unreadItems)
        unreadPlaylists = try container.decodeIfPresent([String].self, forKey: .unreadPlaylists) ?? []
        playlistsFailed = try container.decodeIfPresent(Int.self, forKey: .playlistsFailed) ?? 0
        kindsOffAtStart = try container.decodeIfPresent(Set<ImportKind>.self, forKey: .kindsOffAtStart) ?? []
    }

    /// The songs that go to favourites at the start: the liked songs and every playlist with the
    /// `.favourites` role, each song once.
    public var likedSongCountAtStart: Int {
        MatchWork(songs: savedSongs + playlists.filter { $0.role == .favourites }.flatMap(\.songs)).songs.count
    }

    /// Nothing at all was read.
    public var isEmpty: Bool {
        playlists.isEmpty && savedSongs.isEmpty && albums.isEmpty && artists.isEmpty
    }

    /// Every song in every playlist, counted once per place.
    public var playlistSongCount: Int {
        playlists.reduce(0) { $0 + $1.songs.count }
    }

    /// Adds what another reading found (another file of the same pick). Playlists keep their order and
    /// get a unique ID; a liked song, album or artist already here isn't added twice.
    public mutating func merge(_ other: ImportedLibrary) {
        var ids = Set(playlists.map(\.id))
        for var playlist in other.playlists {
            let base = playlist.id
            var number = 2
            while ids.contains(playlist.id) {
                playlist.id = "\(base)#\(number)"
                number += 1
            }
            ids.insert(playlist.id)
            playlists.append(playlist)
        }
        savedSongs.appendNew(other.savedSongs)
        albums.appendNew(other.albums)
        artists.appendNew(other.artists)
        unreadItems += other.unreadItems
        unreadPlaylists += other.unreadPlaylists
        playlistsFailed += other.playlistsFailed
        kindsOffAtStart.formUnion(other.kindsOffAtStart)
    }
}

/// How playlists are recognised as favourites, and how Apple Music's library maps onto the import (the
/// owner's mapping, C75's join): playlists stay playlists; "Favorite Songs" goes to favourites; the
/// library's albums are albums; its other songs are one group, off to start, made as the playlist
/// "Apple Music Library" when switched on; its artists are offered, off to start.
public enum ImportRoles {
    /// The name a file's playlist of liked songs has (export sites name Spotify's so).
    public static let likedSongsName = "Liked Songs"
    /// The playlist made from Apple Music's library songs, when the user switches them on.
    public static let appleLibraryName = "Apple Music Library"
    public static let appleLibraryID = "apple-music:library-songs"

    /// A playlist file's "Liked Songs", whatever its case.
    public static func isLikedSongs(_ name: String) -> Bool {
        ImportNaming.key(name) == ImportNaming.key(likedSongsName)
    }

    /// Apple Music's playlist of starred songs, by its English names. MusicKit gives no flag, kind or
    /// fixed ID for it; on a phone in another language the user marks it in the choose screen.
    public static func isAppleFavourites(_ name: String) -> Bool {
        ["favorite songs", "favourite songs"].contains(ImportNaming.key(name))
    }

    /// Apple Music's library as the import brings it.
    public static func appleMusicLibrary(
        playlists: [ImportedPlaylist],
        librarySongs: [ImportedSong],
        albums: [ImportedAlbum],
        artists: [ImportedArtist]
    ) -> ImportedLibrary {
        var playlists = playlists.map { playlist in
            var playlist = playlist
            playlist.role = isAppleFavourites(playlist.name) ? .favourites : .playlist
            return playlist
        }
        let favourites = playlists.filter { $0.role == .favourites }.flatMap(\.songs)
        let favouriteIDs = Set(favourites.compactMap(\.sourceID))
        let favouriteNames = Set(favourites.map(songKey))
        let others = librarySongs.filter { song in
            if let id = song.sourceID, favouriteIDs.contains(id) { return false }
            return !favouriteNames.contains(songKey(song))
        }
        if !others.isEmpty {
            playlists.append(ImportedPlaylist(id: appleLibraryID, name: appleLibraryName, songs: others, role: .librarySongs))
        }
        return ImportedLibrary(source: .appleMusic, playlists: playlists, albums: albums, artists: artists, kindsOffAtStart: [.artists])
    }

    private static func songKey(_ song: ImportedSong) -> String {
        [song.title, song.artist, song.album ?? ""].map(ImportNaming.key).joined(separator: "\u{0}")
    }
}

extension Array where Element: Hashable {
    /// Appends the elements not already in the array, in order.
    mutating func appendNew(_ others: [Element]) {
        var seen = Set(self)
        for element in others where seen.insert(element).inserted {
            append(element)
        }
    }
}
