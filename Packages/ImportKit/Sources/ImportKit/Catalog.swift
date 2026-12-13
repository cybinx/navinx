import Foundation

/// A song on the user's server, as the matching needs it (the app makes these from its saved library
/// and from `search3`; ImportKit knows no server).
public struct CatalogSong: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// The song's artist as the server writes it, then each credited artist.
    public var artists: [String]
    public var album: String?
    public var albumArtist: String?
    /// The length in seconds, when known.
    public var duration: TimeInterval?

    public init(id: String, title: String, artists: [String], album: String? = nil, albumArtist: String? = nil, duration: TimeInterval? = nil) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.albumArtist = albumArtist
        self.duration = duration
    }

    var artistNames: [String] { artists + (albumArtist.map { [$0] } ?? []) }
}

/// An album on the user's server.
public struct CatalogAlbum: Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// The album's artist, then each credited artist.
    public var artists: [String]

    public init(id: String, title: String, artists: [String]) {
        self.id = id
        self.title = title
        self.artists = artists
    }
}

/// An artist on the user's server.
public struct CatalogArtist: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What the server holds, indexed by the plain names (`ImportNames`): the app's saved library, with
/// what server searches found added to it.
public struct CatalogIndex: Sendable {
    private var songsByTitle: [String: [CatalogSong]] = [:]
    /// The same songs by their loose key (`ImportNames.looseTitleKey`, C116).
    private var songsByLooseTitle: [String: [CatalogSong]] = [:]
    private var albumsByTitle: [String: [CatalogAlbum]] = [:]
    private var artistsByName: [String: [CatalogArtist]] = [:]
    /// Every artist name a song or album credits, so "is this artist on the server" has an answer for
    /// artists who only appear on others' songs.
    private var creditedArtists: Set<String> = []
    private var songIDs: Set<String> = []
    private var albumIDs: Set<String> = []
    private var artistIDs: Set<String> = []

    public init(songs: [CatalogSong] = [], albums: [CatalogAlbum] = [], artists: [CatalogArtist] = []) {
        add(songs: songs, albums: albums, artists: artists)
    }

    /// Adds what isn't here yet (by ID).
    public mutating func add(songs: [CatalogSong] = [], albums: [CatalogAlbum] = [], artists: [CatalogArtist] = []) {
        for song in songs where songIDs.insert(song.id).inserted {
            songsByTitle[ImportNames.titleKey(song.title), default: []].append(song)
            songsByLooseTitle[ImportNames.looseTitleKey(song.title), default: []].append(song)
            for name in song.artistNames { credit(name) }
        }
        for album in albums where albumIDs.insert(album.id).inserted {
            albumsByTitle[ImportNames.albumKey(album.title), default: []].append(album)
            for name in album.artists { credit(name) }
        }
        for artist in artists where artistIDs.insert(artist.id).inserted {
            artistsByName[ImportNames.artistKey(artist.name), default: []].append(artist)
            credit(artist.name)
        }
    }

    private mutating func credit(_ name: String) {
        creditedArtists.insert(ImportNames.artistKey(name))
        for part in ImportNames.artistParts(name) { creditedArtists.insert(part) }
    }

    public var isEmpty: Bool { songIDs.isEmpty && albumIDs.isEmpty && artistIDs.isEmpty }
    public var songCount: Int { songIDs.count }

    func songs(titleKey: String) -> [CatalogSong] { songsByTitle[titleKey] ?? [] }
    func songs(looseKey: String) -> [CatalogSong] { looseKey.isEmpty ? [] : songsByLooseTitle[looseKey] ?? [] }
    func albums(titleKey: String) -> [CatalogAlbum] { albumsByTitle[titleKey] ?? [] }
    func artists(key: String) -> [CatalogArtist] { artistsByName[key] ?? [] }

    /// Whether any of the names in a credit is on the server at all.
    func knowsArtist(_ credit: String) -> Bool {
        if creditedArtists.contains(ImportNames.artistKey(credit)) { return true }
        return ImportNames.artistParts(credit).contains { creditedArtists.contains($0) }
    }
}

/// What one server search found.
public struct CatalogBatch: Sendable {
    public var songs: [CatalogSong]
    public var albums: [CatalogAlbum]
    public var artists: [CatalogArtist]

    public init(songs: [CatalogSong] = [], albums: [CatalogAlbum] = [], artists: [CatalogArtist] = []) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
    }
}

/// The server's search (`search3`), for what the saved library can't settle. The app gives it.
public protocol ImportServerSearch: Sendable {
    func search(_ query: String) async throws -> CatalogBatch
}
