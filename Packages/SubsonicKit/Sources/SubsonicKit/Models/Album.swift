import Foundation

/// An album (ID3 `album`). Flutter: `lib/models/album.dart`. `songs` is filled by `getAlbum` and
/// empty in lists.
public struct Album: Sendable, Hashable, Identifiable, Decodable {
    public var id: String
    public var name: String
    public var artist: String?
    public var artistID: String?
    public var coverArt: String?
    public var songCount: Int?
    /// Seconds.
    public var duration: Int?
    public var year: Int?
    public var genre: String?
    public var created: Date?
    /// Credited artists (OpenSubsonic `artists`), with combined names split; nil if none.
    public var artists: [ArtistCredit]?
    public var starred: Bool
    public var songs: [Song]
    /// The release's types as tagged (OpenSubsonic `releaseTypes`: "album", "ep", "single", then any
    /// secondary ones such as "compilation"); nil if the server sends none, empty if untagged.
    public var releaseTypes: [String]?
    /// When it first came out (OpenSubsonic `originalReleaseDate`), and this edition (`releaseDate`).
    public var originalReleaseDate: ReleaseDate?
    public var releaseDate: ReleaseDate?

    public init(
        id: String,
        name: String,
        artist: String? = nil,
        artistID: String? = nil,
        coverArt: String? = nil,
        songCount: Int? = nil,
        duration: Int? = nil,
        year: Int? = nil,
        genre: String? = nil,
        created: Date? = nil,
        artists: [ArtistCredit]? = nil,
        starred: Bool = false,
        songs: [Song] = [],
        releaseTypes: [String]? = nil,
        originalReleaseDate: ReleaseDate? = nil,
        releaseDate: ReleaseDate? = nil
    ) {
        self.id = id
        self.name = name
        self.artist = artist
        self.artistID = artistID
        self.coverArt = coverArt
        self.songCount = songCount
        self.duration = duration
        self.year = year
        self.genre = genre
        self.created = created
        self.artists = artists
        self.starred = starred
        self.songs = songs
        self.releaseTypes = releaseTypes
        self.originalReleaseDate = originalReleaseDate
        self.releaseDate = releaseDate
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.lenient()
        id = c.string("id") ?? ""
        name = c.string("name") ?? c.string("album") ?? "Unknown Album"
        artist = c.string("artist")
        artistID = c.string("artistId")
        coverArt = c.string("coverArt")
        songCount = c.int("songCount")
        duration = c.int("duration")
        year = c.int("year")
        genre = c.string("genre")
        created = c.date("created")
        artists = ArtistCredit.expand(c.list("artists"))
        starred = c.has("starred")
        songs = c.list("song") ?? []
        releaseTypes = c.list("releaseTypes", of: String.self)
        originalReleaseDate = c.object("originalReleaseDate", as: ReleaseDate.self)?.nonEmpty
        releaseDate = c.object("releaseDate", as: ReleaseDate.self)?.nonEmpty
    }

    /// `m:ss`, or empty without a duration (Flutter `Album.formattedDuration`).
    public var formattedDuration: String {
        guard let duration else { return "" }
        return "\(duration / 60):" + String(format: "%02d", duration % 60)
    }

    /// The artists to show: credited artists, else `artist` split, else `artistID`.
    public var displayArtists: [ArtistCredit] {
        ArtistCredit.list(artists, fallbackName: artist, fallbackID: artistID)
    }
}

/// A release's date, any part of which may be missing (OpenSubsonic `ItemDate`; Navidrome sends `{}`
/// when it has none).
public struct ReleaseDate: Sendable, Hashable, Codable {
    public var year: Int?
    public var month: Int?
    public var day: Int?

    public init(year: Int? = nil, month: Int? = nil, day: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.lenient()
        year = c.int("year")
        month = c.int("month")
        day = c.int("day")
    }

    /// Nil when no part is known.
    var nonEmpty: ReleaseDate? {
        year == nil && month == nil && day == nil ? nil : self
    }
}

/// The `getAlbumList2` orders the Flutter app uses.
public enum AlbumListType: String, Sendable, CaseIterable {
    case recent
    case newest
    case frequent
    case highest
    case random
    case starred
    case alphabeticalByName
}
