import Foundation
import SubsonicKit

/// Search's filter chips, in Flutter's order.
nonisolated enum SearchFilter: CaseIterable, Hashable {
    case all, songs, artists, albums, playlists

    var title: String {
        switch self {
        case .all: "All"
        case .songs: "Songs"
        case .artists: "Artists"
        case .albums: "Albums"
        case .playlists: "Playlists"
        }
    }
}

/// What Flutter `_buildSearchResults` shows for a result and a filter.
nonisolated struct SearchSections: Equatable {
    enum TopResult: Equatable {
        case artist(Artist), song(Song), album(Album)
    }

    var topResult: TopResult?
    var songs: [Song] = []
    var artists: [Artist] = []
    var albums: [Album] = []
    var playlists: [Playlist] = []
    /// Nothing matched at all, whatever the filter: Flutter's "No results found".
    var isEmpty = false

    /// Nothing to show under the chosen filter, though another one may have matches.
    var showsNothing: Bool {
        topResult == nil && songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty
    }

    /// `guess` is the predicted best guess (N74, D300): under All it is the top result.
    init(result: SearchResult, playlists allPlaylists: [Playlist], query: String, filter: SearchFilter, guess: TopResult? = nil) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching = allPlaylists.filter { $0.name.lowercased().contains(query) }
        isEmpty = result.isEmpty && matching.isEmpty
        guard !isEmpty else { return }

        // Flutter shows a top result under All and Songs only; under Songs, artists can't take it.
        if filter == .all || filter == .songs {
            if filter == .all, let guess {
                topResult = guess
            } else if filter == .all, let artist = result.artists.first {
                topResult = .artist(artist)
            } else if let song = result.songs.first {
                topResult = .song(song)
            } else if let album = result.albums.first {
                topResult = .album(album)
            }
        }
        if filter == .all || filter == .songs { songs = Array(result.songs.prefix(filter == .all ? 5 : 20)) }
        if filter == .all || filter == .artists { artists = result.artists }
        if filter == .all || filter == .albums { albums = result.albums }
        if filter == .all || filter == .playlists { playlists = matching }
    }
}

/// What Search shows with nothing searched (D210): the recent searches when there are any, otherwise
/// a quiet prompt saying what can be searched.
nonisolated enum SearchIdleState: Equatable {
    case recents
    case prompt(detail: String)

    static let promptTitle = "Search your library"

    /// `searchesServer` is whether a search goes to the server; without one it looks through the
    /// downloaded songs and the playlists kept from the last sync, by name.
    init(hasRecents: Bool, searchesServer: Bool) {
        if hasRecents {
            self = .recents
        } else {
            self = .prompt(detail: searchesServer ? "Songs, albums, artists and playlists" : "Downloaded songs and playlists")
        }
    }
}

/// Flutter's recent searches: newest first, at most 8, for this run of the app.
nonisolated struct RecentSearches: Equatable {
    private(set) var queries: [String] = []

    /// A search that is run again moves to the front instead of staying where it was.
    mutating func add(_ query: String) {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        queries.removeAll { $0 == query }
        queries.insert(query, at: 0)
        if queries.count > 8 { queries.removeLast() }
    }

    mutating func remove(_ query: String) {
        queries.removeAll { $0 == query }
    }

    mutating func clear() {
        queries = []
    }
}

/// The close spellings of an artist's name (C106, D283), added under what the server found: the
/// artists, then their albums and songs, each left out where the server already has it.
nonisolated enum CloseMatches {
    static func adding(artists: [Artist], albums: [Album], songs: [Song], to exact: SearchResult) -> SearchResult {
        var result = exact
        let artistIDs = Set(exact.artists.map(\.id))
        result.artists += artists.filter { !artistIDs.contains($0.id) }
        let albumIDs = Set(exact.albums.map(\.id))
        result.albums += albums.filter { !albumIDs.contains($0.id) }.removingRepeats()
        let songIDs = Set(exact.songs.map(\.id))
        result.songs += songs.filter { !songIDs.contains($0.id) }.removingRepeats()
        return result
    }

    /// The song is the artist's: by ID, among its credits, or by the same name.
    static func isBy(_ song: Song, _ artist: Artist) -> Bool {
        if song.artistID == artist.id || song.artists?.contains(where: { $0.id == artist.id }) == true { return true }
        guard let name = song.artist else { return false }
        return ArtistSpelling.foldedWords(name) == ArtistSpelling.foldedWords(artist.name)
    }
}

private extension Array where Element: Identifiable {
    nonisolated func removingRepeats() -> [Element] {
        var seen = Set<Element.ID>()
        return filter { seen.insert($0.id).inserted }
    }
}

/// Search's guesses as the words are typed (N74, D300): the library on the phone, asked on every
/// keystroke before the server's search; the server's finds go under them.
nonisolated enum SearchPrediction {
    /// The index of the library's artists, albums and songs, built off the main actor.
    @concurrent static func index(artists: [Artist], albums: [Album], songs: [Song]) async -> PredictiveIndex {
        PredictiveIndex(artists: artists, albums: albums, songs: songs)
    }

    /// The guesses for `query`, off the main actor.
    @concurrent static func predict(_ query: String, in index: PredictiveIndex) async -> PredictiveIndex.Prediction {
        index.predict(query)
    }

    /// The guesses first, in their order, then what only the server found; without guesses, the
    /// server's as they came.
    static func merging(_ server: SearchResult?, under prediction: PredictiveIndex.Prediction?) -> SearchResult {
        guard let prediction, !prediction.isEmpty else { return server ?? SearchResult() }
        guard let server else { return prediction.result }
        return CloseMatches.adding(artists: server.artists, albums: server.albums, songs: server.songs, to: prediction.result)
    }

    /// The guesses are good enough to stand for an exact find: a name starts with the words, not only
    /// a letter or two off ("Did you mean" is for those).
    static func hasExactGuess(_ prediction: PredictiveIndex.Prediction?) -> Bool {
        guard let quality = prediction?.bestQuality else { return false }
        return quality <= .wordStart
    }
}

extension SearchSections.TopResult {
    nonisolated init(_ guess: PredictiveIndex.Guess) {
        switch guess {
        case .artist(let artist): self = .artist(artist)
        case .album(let album): self = .album(album)
        case .song(let song): self = .song(song)
        }
    }
}
