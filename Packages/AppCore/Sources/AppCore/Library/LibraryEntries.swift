import Foundation
import SubsonicKit

/// How the Library's playlists are ordered (D21, D385); what has no such information keeps the server's
/// order, after what has it.
/// - `recentlyPlayed` (the default, D385): the ones played from on this device, the latest first, then
///   the rest as `recents`. Navidrome keeps no date a playlist was played, so it is this device's
///   (`PlaylistPlays`).
/// - `recents`: by last changed.
/// - `latestAdditions`: newest first.
/// - `creator`: by owner, then name.
///
/// The choice is a setting (`storageKey`), kept across launches, the car's lists following it.
public nonisolated enum LibrarySort: String, CaseIterable, Hashable, Sendable {
    // The raw values are what is saved: never change them.
    case recentlyPlayed, recents, latestAdditions, alphabetical, creator

    /// The setting's key in `UserDefaults`.
    public static let storageKey = "library_playlist_sort"

    /// The chosen sort; Recently played for anyone who never chose one (D385).
    public static func stored(in defaults: UserDefaults = .standard) -> LibrarySort {
        defaults.string(forKey: storageKey).flatMap(LibrarySort.init(rawValue:)) ?? .recentlyPlayed
    }

    public var title: String {
        switch self {
        case .recentlyPlayed: "Recently played"
        case .recents: "Recents"
        case .latestAdditions: "Recently added"
        case .alphabetical: "Alphabetical"
        case .creator: "Creator"
        }
    }
}

public nonisolated struct LibraryEntry: Identifiable, Sendable {
    public enum Kind: Sendable {
        case heartedSongs, offlineSongs
        case playlist(Playlist)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String
}

/// The Library tab's rows (D210): Liked Songs, Downloaded Songs, then the account's playlists.
public nonisolated enum LibraryEntries: Sendable {
    /// What the list is built from. Equatable, so the Library builds it again only when one changes.
    public struct Source: Equatable, Sendable {
        public var playlists: [Playlist] = []
        /// How many songs are downloaded, for the Downloaded Songs row.
        public var downloadedCount = 0
        /// When each playlist was last played from on this device, by ID (`PlaylistPlays`), for
        /// `recentlyPlayed`.
        public var plays: [String: Date] = [:]

        public init(playlists: [Playlist] = [], downloadedCount: Int = 0, plays: [String: Date] = [:]) {
            self.playlists = playlists
            self.downloadedCount = downloadedCount
            self.plays = plays
        }
    }

    public static func build(sort: LibrarySort, source: Source) -> [LibraryEntry] {
        var items: [LibraryEntry] = [
            .init(id: "heartedSongs", kind: .heartedSongs, title: "Liked Songs", subtitle: "Playlist • Favorites"),
            .init(
                id: "offlineSongs",
                kind: .offlineSongs,
                title: "Downloaded Songs",
                subtitle: "\(CountText.of(source.downloadedCount, "song")) saved offline"
            ),
        ]
        items += sortedPlaylists(source.playlists, sort, plays: source.plays).map {
            .init(id: "playlist-\($0.id)", kind: .playlist($0), title: $0.name, subtitle: "Playlist • \(CountText.of($0.songCount ?? 0, "song"))")
        }
        return items
    }

    /// The same, off the main actor.
    @concurrent public static func buildInBackground(sort: LibrarySort, source: Source) async -> [LibraryEntry] {
        build(sort: sort, source: source)
    }

    /// Offline, Liked Songs (the server's list) is greyed out, and opens to say it needs the server
    /// (D52). Downloaded Songs and the playlists stay as they are.
    public static func isGreyed(_ kind: LibraryEntry.Kind, isOffline: Bool) -> Bool {
        guard isOffline else { return false }
        if case .heartedSongs = kind { return true }
        return false
    }

    // MARK: Sorting

    private static func sortedPlaylists(_ list: [Playlist], _ sort: LibrarySort, plays: [String: Date]) -> [Playlist] {
        switch sort {
        // The played ones by their last play, the rest after them as Recents; the same play date keeps
        // Recents' order too (the sort is stable).
        case .recentlyPlayed: ordered(sortedPlaylists(list, .recents, plays: plays), descending: true) { plays[$0.id] }
        case .recents: ordered(list, descending: true) { $0.changed }
        case .latestAdditions: ordered(list, descending: true) { $0.created }
        case .alphabetical: ordered(list) { $0.name.lowercased() }
        case .creator: ordered(list) { creatorKey($0.owner, $0.name) }
        }
    }

    private static func creatorKey(_ creator: String?, _ name: String) -> String? {
        creator.map { "\($0.lowercased())\u{0}\(name.lowercased())" }
    }

    /// A stable sort on a key worked out once per item; items without a key go last, in their order.
    private static func ordered<T, Key: Comparable>(_ list: [T], descending: Bool = false, by key: (T) -> Key?) -> [T] {
        list.enumerated()
            .map { (item: $0.element, offset: $0.offset, key: key($0.element)) }
            .sorted { a, b in
                switch (a.key, b.key) {
                case let (x?, y?) where x != y: descending ? x > y : x < y
                case (_?, nil): true
                case (nil, _?): false
                default: a.offset < b.offset
                }
            }
            .map(\.item)
    }
}

extension Artist {
    /// The artist's identity in a list (`ForEach`, a row's ID). The server's ID alone isn't one:
    /// `SubsonicClient.artists()` turns a combined name ("Simon & Garfunkel") into one artist per
    /// name, all with that entry's ID. Names are unique there, so ID and name together are. Pages
    /// and requests still use `id`.
    public nonisolated var listKey: String { "\(id)\u{0}\(name)" }
}

extension [LibraryRoute] {
    /// Pushes `route` unless it is already on top: a second tap on a toolbar button while its page
    /// is still sliding in would push it twice.
    public mutating func pushOnce(_ route: LibraryRoute) {
        if last != route { append(route) }
    }
}
