import Foundation
import SubsonicKit

/// The Mac's browse lists (D311, M4): Albums, Artists and Songs from the synced library, with their sorts and
/// type-to-filter. Pure, so the lists are worked out off the main actor and tested.
public nonisolated enum LibraryBrowse: Sendable {
    /// The Albums list's orders, where the library's data has them.
    public enum AlbumSort: CaseIterable, Hashable, Sendable {
        case name, artist, year, dateAdded

        public var title: String {
            switch self {
            case .name: "Name"
            case .artist: "Artist"
            case .year: "Year"
            case .dateAdded: "Recently Added"
            }
        }
    }

    /// The Artists list's orders: an artist has only a name and an album count.
    public enum ArtistSort: CaseIterable, Hashable, Sendable {
        case name, albumCount

        public var title: String {
            switch self {
            case .name: "Name"
            case .albumCount: "Most Albums"
            }
        }
    }

    /// Whether `text` holds every word of the filter, ignoring case and accents.
    static func matches(_ filter: [String], _ texts: [String?]) -> Bool {
        guard !filter.isEmpty else { return true }
        let haystack = texts.compactMap { $0 }.joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return filter.allSatisfy { haystack.contains($0) }
    }

    static func words(_ filter: String) -> [String] {
        filter.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    static func before(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    /// The albums whose name or artist holds the filter's words, in the chosen order: by name; by artist, then
    /// year, then name; newest year first (none last); latest added first (none last).
    public static func albums(_ albums: [Album], sort: AlbumSort, filter: String) -> [Album] {
        let words = words(filter)
        let shown = albums.filter { matches(words, [$0.name, $0.artist]) }
        return shown.sorted { a, b in
            switch sort {
            case .name:
                return before(a.name, b.name)
            case .artist:
                let artistA = a.artist ?? "", artistB = b.artist ?? ""
                if artistA != artistB { return before(artistA, artistB) }
                if a.year != b.year { return (a.year ?? 0) < (b.year ?? 0) }
                return before(a.name, b.name)
            case .year:
                if a.year != b.year { return (a.year ?? Int.min) > (b.year ?? Int.min) }
                return before(a.name, b.name)
            case .dateAdded:
                if a.created != b.created { return (a.created ?? .distantPast) > (b.created ?? .distantPast) }
                return before(a.name, b.name)
            }
        }
    }

    /// The artists whose name holds the filter's words: by name, or most albums first.
    public static func artists(_ artists: [Artist], sort: ArtistSort, filter: String) -> [Artist] {
        let words = words(filter)
        let shown = artists.filter { matches(words, [$0.name]) }
        return shown.sorted { a, b in
            switch sort {
            case .name:
                return before(a.name, b.name)
            case .albumCount:
                if a.albumCount != b.albumCount { return (a.albumCount ?? 0) > (b.albumCount ?? 0) }
                return before(a.name, b.name)
            }
        }
    }

    /// The songs whose title, artist or album holds the filter's words, in the library's order.
    public static func songs(_ songs: [Song], filter: String) -> [Song] {
        let words = words(filter)
        guard !words.isEmpty else { return songs }
        return songs.filter { matches(words, [$0.title, $0.artist, $0.album]) }
    }

    @concurrent public static func albumsInBackground(_ albums: [Album], sort: AlbumSort, filter: String) async -> [Album] {
        self.albums(albums, sort: sort, filter: filter)
    }

    @concurrent public static func artistsInBackground(_ artists: [Artist], sort: ArtistSort, filter: String) async -> [Artist] {
        self.artists(artists, sort: sort, filter: filter)
    }

    @concurrent public static func songsInBackground(_ songs: [Song], filter: String) async -> [Song] {
        self.songs(songs, filter: filter)
    }
}
