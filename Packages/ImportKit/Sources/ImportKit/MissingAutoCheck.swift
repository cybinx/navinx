import Foundation

// N84 (D352): Check Again by itself, and the liked songs' remembered ones on the Liked Songs page (D353).

/// Check Again by itself (D352): at launch and sign-in once the library is there, and when the server's
/// library changes. It writes only what the user's own Check Again would write without a question: the
/// sure arrivals (songs into their made playlists at their places, a waiting part once complete, liked
/// songs, albums and artists). A close match (another version, a similar title) is never taken: it stays
/// for the user's Check Again. Pure: the app runs it with its saved library, its server and its writer.
public enum MissingAutoCheck {
    /// The server searches one run may make; the rest wait for the next run (`State.cursor`).
    public static let searchLimit = 200
    /// The shortest time between two asks of the server whether its library changed (a foreground return).
    public static let stampInterval: TimeInterval = 60

    /// What is kept per account between runs.
    public struct State: Sendable, Hashable, Codable {
        /// The server's library as last seen (`ScanStatus.libraryStamp`); nil before the first look, or
        /// when the server doesn't say.
        public var stamp: String?
        /// A pass of searches for that library isn't finished.
        public var searchesLeft = false
        /// Where the next run's searches start, among the items the saved library leaves unsure.
        public var cursor = 0
        /// The saved library's sync the last run matched against.
        public var librarySynced: Date?
        /// When the server was last asked for its stamp.
        public var stampChecked: Date?
        /// What the runs added since `addedSince` (songs, albums and artists), for the Missing Music page.
        public var added = 0
        public var addedSince: Date?
        public var lastRun: Date?

        public init() {}

        /// The saved form's keys (D171).
        private enum CodingKeys: String, CodingKey {
            case stamp = "stamp"
            case searchesLeft = "searchesLeft"
            case cursor = "cursor"
            case librarySynced = "librarySynced"
            case stampChecked = "stampChecked"
            case added = "added"
            case addedSince = "addedSince"
            case lastRun = "lastRun"
        }

        /// A run wrote `count` things.
        public mutating func record(added count: Int, at now: Date) {
            lastRun = now
            guard count > 0 else { return }
            if addedSince == nil || added == 0 { addedSince = now }
            added += count
        }
    }

    /// Whether a run goes now, whether it searches the server, and the state with a new stamp taken.
    public struct Plan: Sendable, Hashable {
        public var runs: Bool
        public var searches: Bool
        public var state: State
    }

    /// Nothing runs for an empty list. A new stamp (the server's library changed, or the first look)
    /// starts a pass of searches, `searchLimit` a run, carried on by the next runs until it is through.
    /// Without searches, a run goes only when the saved library has synced since the last run (new songs
    /// in it are matched without asking the server anything). No stamp (the server didn't answer, or
    /// doesn't say, or is scanning) changes nothing.
    public static func plan(_ state: State, list: MissingList, stamp: String?, librarySynced: Date?) -> Plan {
        var next = state
        guard !list.isEmpty else { return Plan(runs: false, searches: false, state: next) }
        if let stamp, stamp != state.stamp {
            next.stamp = stamp
            next.searchesLeft = true
            next.cursor = 0
        }
        let libraryIsNew = librarySynced != nil && librarySynced != state.librarySynced
        let searches = next.searchesLeft
        return Plan(runs: searches || libraryIsNew, searches: searches, state: next)
    }

    /// Whether a foreground return asks the server for its stamp: not within `stampInterval` of the last
    /// ask, and never for an empty list.
    public static func asksStamp(_ state: State, list: MissingList, now: Date) -> Bool {
        guard !list.isEmpty else { return false }
        guard let checked = state.stampChecked else { return true }
        return now.timeIntervalSince(checked) >= stampInterval
    }

    /// The searches of this run: at most `limit` of the items the saved library leaves unsure, from
    /// `cursor` (from the start again if the list has shrunk below it), and where the next run starts.
    public static func window(_ work: MatchWork, savedLibrary report: MatchReport, cursor: Int, limit: Int = searchLimit) -> (work: MatchWork, next: Int, finished: Bool) {
        enum Item { case song(ImportedSong), album(ImportedAlbum), artist(ImportedArtist) }
        var unsettled: [Item] = []
        unsettled += work.songs.filter { !(report.songs[$0]?.isSure ?? false) }.map(Item.song)
        unsettled += work.albums.filter { !(report.albums[$0]?.isSure ?? false) }.map(Item.album)
        unsettled += work.artists.filter { !(report.artists[$0]?.isSure ?? false) }.map(Item.artist)
        let start = cursor < unsettled.count ? max(cursor, 0) : 0
        let end = min(start + max(limit, 0), unsettled.count)
        var songs: [ImportedSong] = [], albums: [ImportedAlbum] = [], artists: [ImportedArtist] = []
        for item in unsettled[start..<end] {
            switch item {
            case .song(let song): songs.append(song)
            case .album(let album): albums.append(album)
            case .artist(let artist): artists.append(artist)
            }
        }
        let finished = end >= unsettled.count
        return (MatchWork(songs: songs, albums: albums, artists: artists), finished ? 0 : end, finished)
    }

    /// One run's matching: the saved library for every entry, and with `searches` the server's search for
    /// this run's window. A window the server didn't answer in full isn't counted as done: the next run
    /// tries it again.
    public static func arrivals(
        of list: MissingList,
        savedLibrary: CatalogIndex,
        search: (any ImportServerSearch)?,
        cursor: Int,
        limit: Int = searchLimit,
        pause: Duration = .milliseconds(40)
    ) async -> (arrivals: [Arrival], next: Int, finished: Bool) {
        let work = list.work
        var report = MatchReport(work: work, index: savedLibrary)
        guard let search, limit > 0 else { return (list.arrivals(from: report), cursor, false) }
        let window = window(work, savedLibrary: report, cursor: cursor, limit: limit)
        let searched = await ImportMatching.run(window.work, savedLibrary: savedLibrary, search: search, limit: limit, pause: pause)
        for (song, verdict) in searched.songs { report.songs[song] = verdict }
        for (album, verdict) in searched.albums { report.albums[album] = verdict }
        for (artist, verdict) in searched.artists { report.artists[artist] = verdict }
        if searched.unchecked > 0 { return (list.arrivals(from: report), cursor, false) }
        return (list.arrivals(from: report), window.next, window.finished)
    }

    /// The arrivals taken without asking: the sure ones, for entries still missing on `list` (the list as
    /// it is now; a manual check may have taken some meanwhile).
    public static func taken(_ arrivals: [Arrival], on list: MissingList) -> [Arrival] {
        let missing = Set(list.groups.flatMap { $0.missing.map(\.id) })
        return arrivals.filter { !$0.isClose && missing.contains($0.entry.id) }
    }

    /// The list with the sure arrivals taken, and what it writes now: exactly what Check Again writes for
    /// the same arrivals with no close match switched on (a part that waits and isn't complete keeps them
    /// as found, written once it is).
    public static func outcome(of list: MissingList, arrivals: [Arrival]) -> (list: MissingList, writes: [MissingWrite]) {
        var list = list
        list.take(taken(arrivals, on: list))
        return (list, list.writes())
    }

    /// What a run's writes added, for the page's line.
    public static func addedCount(_ outcome: ImportOutcome) -> Int {
        outcome.addedSongs + outcome.madePlaylists.reduce(0) { $0 + $1.songCount } + outcome.favouritedSongs + outcome.favouritedAlbums + outcome.favouritedArtists
    }
}

/// The liked songs' remembered ones on the Liked Songs page (D353): greyed rows in a group of their own
/// after the liked songs (liked songs have no order of the source's to stand in). From the list's liked
/// songs groups that don't wait (a waiting part has none of its songs liked yet, as a waiting playlist
/// isn't made, D265); one row per song however many imports remember it.
public enum MissingLiked {
    public struct Row: Sendable, Hashable, Identifiable {
        public var id: String
        /// The song as remembered (the first import's).
        public var entry: MissingEntry
        /// Its group, for the check.
        public var group: MissingGroup
        /// Every entry that remembers this song (they all go when it is liked or forgotten).
        public var entryIDs: [UUID]
    }

    public static func groups(in list: MissingList) -> [MissingGroup] {
        list.groups.filter { $0.kind == .savedSongs && !$0.waits && !$0.missing.isEmpty }
    }

    /// The rows, in the order the imports remembered them.
    public static func rows(_ list: MissingList) -> [Row] {
        var rows: [Row] = []
        var byKey: [String: Int] = [:]
        for group in groups(in: list) {
            for entry in group.missing.sorted(by: { $0.position < $1.position }) {
                let key = [entry.title, entry.artist, entry.album ?? ""].map { $0.lowercased() }.joined(separator: "\u{0}")
                if let at = byKey[key] {
                    rows[at].entryIDs.append(entry.id)
                } else {
                    byKey[key] = rows.count
                    rows.append(Row(id: key, entry: entry, group: group, entryIDs: [entry.id]))
                }
            }
        }
        return rows
    }

    /// Shown with the server only (offline the page has no liked songs to stand among).
    public static func shows(isOnline: Bool) -> Bool { isOnline }
}

extension MissingList {
    /// Liked songs taken off the list once liked on the server (or forgotten): every remembered entry
    /// of the song, in any liked songs group.
    public mutating func liked(_ entryIDs: Set<UUID>) {
        for index in groups.indices where groups[index].kind == .savedSongs {
            groups[index].entries.removeAll { entryIDs.contains($0.id) }
        }
        dropEmpty()
    }
}
