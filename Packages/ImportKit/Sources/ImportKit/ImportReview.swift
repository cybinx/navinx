import Foundation

/// After the matching: the close matches to answer, the parts with missing music and their choices, and
/// the plan to write. Pure: built from what was read, the selection and the report.
public struct ImportReview: Sendable {
    public let library: ImportedLibrary
    public let selection: ImportSelection
    public let report: MatchReport
    /// The user's answers to the close matches: yes takes the server's item, no makes it missing.
    public var closeAnswers: [CloseItem: Bool] = [:]

    public init(library: ImportedLibrary, selection: ImportSelection, report: MatchReport) {
        self.library = library
        self.selection = selection
        self.report = report
    }

    // MARK: - Close matches

    /// Every close match, once, in the source's order: songs, then albums, then artists.
    public var closeItems: [CloseItem] {
        let work = selection.work(in: library)
        return work.songs.filter { report.songs[$0]?.isClose == true }.map(CloseItem.song)
            + work.albums.filter { report.albums[$0]?.isClose == true }.map(CloseItem.album)
            + work.artists.filter { report.artists[$0]?.isClose == true }.map(CloseItem.artist)
    }

    public var unansweredCloseCount: Int {
        closeItems.filter { closeAnswers[$0] == nil }.count
    }

    public mutating func answerAll(_ yes: Bool) {
        for item in closeItems { closeAnswers[item] = yes }
    }

    /// The server's song for a source song, after the answers; nil when missing (or not answered yet).
    public func found(_ song: ImportedSong) -> CatalogSong? {
        switch report.songs[song] {
        case .sure(let found, _): found
        case .close(let found, _): closeAnswers[.song(song)] == true ? found : nil
        case .missing, .none: nil
        }
    }

    public func found(_ album: ImportedAlbum) -> CatalogAlbum? {
        switch report.albums[album] {
        case .sure(let found, _): found
        case .close(let found, _): closeAnswers[.album(album)] == true ? found : nil
        case .missing, .none: nil
        }
    }

    public func found(_ artist: ImportedArtist) -> CatalogArtist? {
        switch report.artists[artist] {
        case .sure(let found, _): found
        case .close(let found, _): closeAnswers[.artist(artist)] == true ? found : nil
        case .missing, .none: nil
        }
    }

    /// Why a song is missing (a refused close match says so).
    public func missingReason(_ song: ImportedSong) -> MatchReason {
        if case .close = report.songs[song] { return .refused }
        return report.songs[song]?.reason ?? .notOnServer
    }

    // MARK: - The parts

    /// One part's counts and its missing items.
    public struct Part: Sendable, Identifiable {
        public var id: ImportGroup
        public var title: String
        public var total: Int
        public var found: Int
        /// The missing songs (playlists, liked songs) with their places, or the missing albums or artists
        /// as entries (an artist's name in `title`).
        public var missing: [MissingEntry]
        /// Why each missing one is missing, by the entry's ID.
        public var reasons: [UUID: MatchReason] = [:]

        public var hasMissing: Bool { !missing.isEmpty }
    }

    /// Each chosen playlist, then the liked songs, the albums and the artists (those chosen and not empty).
    public var parts: [Part] {
        var parts: [Part] = []
        for playlist in selection.playlists(in: library) {
            parts.append(songPart(.playlist(playlist.id), title: playlist.name, songs: playlist.songs))
        }
        let liked = selection.savedSongs(in: library)
        if !liked.isEmpty {
            parts.append(songPart(.savedSongs, title: Self.likedTitle(library.source), songs: liked))
        }
        let albums = selection.albums(in: library)
        if !albums.isEmpty {
            var reasons: [UUID: MatchReason] = [:]
            let missing = albums.enumerated().filter { found($0.element) == nil }.map { item in
                let entry = MissingEntry(title: item.element.title, artist: item.element.artist, position: item.offset)
                reasons[entry.id] = report.albums[item.element]?.isClose == true ? .refused : report.albums[item.element]?.reason ?? .notOnServer
                return entry
            }
            parts.append(Part(id: .albums, title: "Albums", total: albums.count, found: albums.count - missing.count, missing: missing, reasons: reasons))
        }
        let artists = selection.artists(in: library)
        if !artists.isEmpty {
            var reasons: [UUID: MatchReason] = [:]
            let missing = artists.enumerated().filter { found($0.element) == nil }.map { item in
                let entry = MissingEntry(title: item.element.name, artist: "", position: item.offset)
                reasons[entry.id] = report.artists[item.element]?.isClose == true ? .refused : report.artists[item.element]?.reason ?? .artistNotOnServer
                return entry
            }
            parts.append(Part(id: .artists, title: "Artists", total: artists.count, found: artists.count - missing.count, missing: missing, reasons: reasons))
        }
        return parts
    }

    /// "Liked Songs", from every source (Apple Music's are its "Favorite Songs"), as the Library tab's.
    public static func likedTitle(_ source: ImportSource) -> String {
        "Liked Songs"
    }

    private func songPart(_ id: ImportGroup, title: String, songs: [ImportedSong]) -> Part {
        var reasons: [UUID: MatchReason] = [:]
        let missing = songs.enumerated().filter { found($0.element) == nil }.map { item in
            let entry = MissingEntry(song: item.element, position: item.offset, foundID: nil)
            reasons[entry.id] = missingReason(item.element)
            return entry
        }
        return Part(id: id, title: title, total: songs.count, found: songs.count - missing.count, missing: missing, reasons: reasons)
    }

    /// The distinct songs chosen (playlists and liked songs), and how many are on the server.
    public var songTotals: (total: Int, found: Int) {
        let songs = MatchWork(songs: selection.playlists(in: library).flatMap(\.songs) + selection.savedSongs(in: library)).songs
        return (songs.count, songs.filter { found($0) != nil }.count)
    }

    /// The parts that need a choice: those with missing music.
    public var partsNeedingChoice: [ImportGroup] {
        parts.filter(\.hasMissing).map(\.id)
    }

    /// What Wait costs the playlists, folded into "Choose for All"'s Wait: nil when no playlist has
    /// missing music (the playlists with none are made whatever is chosen).
    public var waitPlaylistsNote: String? {
        let playlists = parts.filter { if case .playlist = $0.id { true } else { false } }
        let waiting = playlists.filter(\.hasMissing).count
        if waiting == 0 { return nil }
        return waiting == playlists.count ? "no playlists are made now" : "playlists with missing songs aren't made now"
    }

    /// The confirm stays off until every part with missing music has its choice (and something was
    /// chosen at all).
    public func isReady(_ choices: [ImportGroup: MissingChoice]) -> Bool {
        partsNeedingChoice.allSatisfy { choices[$0] != nil }
    }

    // MARK: - The plan

    /// Exactly what will be written, and what remembered, for these choices. `ownedPlaylistNames`: the
    /// user's own playlists on the server, for the same-name rule. Nothing is written or dropped for a
    /// part with missing music that has no choice: such a part is neither made nor remembered (and
    /// `isReady` is false).
    public func plan(choices: [ImportGroup: MissingChoice], ownedPlaylistNames: [String]) -> ImportPlan {
        var plan = ImportPlan(source: library.source)
        var taken = Set(ownedPlaylistNames.map(ImportNaming.key))
        func choice(for part: Part) -> MissingChoice? {
            part.hasMissing ? choices[part.id] : .importNow
        }

        for playlist in selection.playlists(in: library) {
            let part = songPart(.playlist(playlist.id), title: playlist.name, songs: playlist.songs)
            guard let choice = choice(for: part) else { plan.undecided.append(part.id); continue }
            let name = ImportNaming.name(for: playlist.name, source: library.source, taken: taken)
            // Each with its neighbour on the server, so its playlist's page can show it in place (C79).
            let entries = MissingEntry.anchored(playlist.songs.enumerated().map { MissingEntry(song: $0.element, position: $0.offset, foundID: found($0.element)?.id) })
            switch choice {
            case .leaveOut:
                plan.leftOut.append(part.id)
            case .wait:
                taken.insert(ImportNaming.key(name))
                plan.remember.append(MissingGroup(kind: .playlist, name: playlist.name, source: library.source, waits: true, entries: entries))
            case .importNow:
                taken.insert(ImportNaming.key(name))
                let songIDs = entries.compactMap(\.foundID)
                if songIDs.isEmpty {
                    // Nothing of it is there yet: made with the first songs that arrive.
                    plan.remember.append(MissingGroup(kind: .playlist, name: playlist.name, source: library.source, waits: false, entries: entries))
                } else {
                    plan.playlists.append(ImportPlan.NewPlaylist(sourceID: playlist.id, sourceName: playlist.name, name: name, songIDs: songIDs, entries: entries))
                }
            }
        }

        let liked = selection.savedSongs(in: library)
        if !liked.isEmpty {
            let part = songPart(.savedSongs, title: Self.likedTitle(library.source), songs: liked)
            let entries = liked.enumerated().map { MissingEntry(song: $0.element, position: $0.offset, foundID: found($0.element)?.id) }
            fold(choice(for: part), part: part, kind: .savedSongs, entries: entries, into: &plan)
        }
        let albums = selection.albums(in: library)
        if !albums.isEmpty, let part = parts.first(where: { $0.id == .albums }) {
            let entries = albums.enumerated().map { MissingEntry(title: $0.element.title, artist: $0.element.artist, position: $0.offset, foundID: found($0.element)?.id) }
            fold(choice(for: part), part: part, kind: .albums, entries: entries, into: &plan)
        }
        let artists = selection.artists(in: library)
        if !artists.isEmpty, let part = parts.first(where: { $0.id == .artists }) {
            let entries = artists.enumerated().map { MissingEntry(title: $0.element.name, artist: "", position: $0.offset, foundID: found($0.element)?.id) }
            fold(choice(for: part), part: part, kind: .artists, entries: entries, into: &plan)
        }
        return plan
    }

    /// Liked songs, albums or artists, by their choice.
    private func fold(_ choice: MissingChoice?, part: Part, kind: MissingGroup.Kind, entries: [MissingEntry], into plan: inout ImportPlan) {
        guard let choice else { plan.undecided.append(part.id); return }
        switch choice {
        case .leaveOut:
            plan.leftOut.append(part.id)
        case .wait:
            plan.remember.append(MissingGroup(kind: kind, source: library.source, waits: true, entries: entries))
        case .importNow:
            var seen = Set<String>()
            let found = entries.filter { entry in entry.foundID.map { seen.insert($0).inserted } ?? false }
            switch kind {
            case .savedSongs: plan.favouriteSongs = found
            case .albums: plan.favouriteAlbums = found
            case .artists: plan.favouriteArtists = found
            case .playlist: break
            }
            let missing = entries.filter(\.isMissing)
            if !missing.isEmpty {
                plan.remember.append(MissingGroup(kind: kind, source: library.source, waits: false, entries: missing))
            }
        }
    }

}

/// Exactly what one import writes and remembers.
public struct ImportPlan: Sendable, Hashable {
    public struct NewPlaylist: Sendable, Hashable {
        public var sourceID: String
        public var sourceName: String
        /// The name it is made with (after the same-name rule; the writer checks it once more).
        public var name: String
        /// The songs found, in the source's order.
        public var songIDs: [String]
        /// Every song of the source's playlist with its place, found ones with their IDs: the missing ones
        /// are remembered once the playlist is made, and all of them if making it fails.
        public var entries: [MissingEntry]

        public var missing: [MissingEntry] { entries.filter(\.isMissing) }
    }

    public var source: ImportSource
    public var playlists: [NewPlaylist] = []
    /// The found liked songs, albums and artists to favourite (one each per server ID).
    public var favouriteSongs: [MissingEntry] = []
    public var favouriteAlbums: [MissingEntry] = []
    public var favouriteArtists: [MissingEntry] = []

    public var favouriteSongIDs: [String] { favouriteSongs.compactMap(\.foundID) }
    public var favouriteAlbumIDs: [String] { favouriteAlbums.compactMap(\.foundID) }
    public var favouriteArtistIDs: [String] { favouriteArtists.compactMap(\.foundID) }
    /// What goes onto the Missing Music list as it is (waiting parts, missing liked songs, albums and
    /// artists, playlists with nothing found yet). The made playlists' missing songs join after making.
    public var remember: [MissingGroup] = []
    /// Parts the user left out.
    public var leftOut: [ImportGroup] = []
    /// Parts with missing music and no choice: neither written nor remembered.
    public var undecided: [ImportGroup] = []

    public init(source: ImportSource) {
        self.source = source
    }

    /// The distinct songs written now (into playlists or as favourites).
    public var songCount: Int {
        Set(playlists.flatMap(\.songIDs) + favouriteSongIDs).count
    }

    /// The distinct songs, albums and artists remembered as missing.
    public var rememberedCount: Int {
        var songs = Set<String>(), others = 0
        for entry in playlists.flatMap(\.missing) { songs.insert(Self.songKey(entry)) }
        for group in remember {
            for entry in group.missing {
                switch group.kind {
                case .playlist, .savedSongs: songs.insert(Self.songKey(entry))
                case .albums, .artists: others += 1
                }
            }
        }
        return songs.count + others
    }

    static func songKey(_ entry: MissingEntry) -> String {
        "\(entry.title)\u{0}\(entry.artist)\u{0}\(entry.album ?? "")"
    }

    /// Nothing to write and nothing to remember.
    public var isEmpty: Bool {
        playlists.isEmpty && favouriteSongIDs.isEmpty && favouriteAlbumIDs.isEmpty && favouriteArtistIDs.isEmpty && remember.isEmpty
    }

    /// The confirm button's words: "Import 412 songs, remember 68 missing".
    public var confirmTitle: String {
        var things: [String] = []
        if songCount > 0 { things.append(Self.count(songCount, "song")) }
        if !favouriteAlbumIDs.isEmpty { things.append(Self.count(favouriteAlbumIDs.count, "album")) }
        if !favouriteArtistIDs.isEmpty { things.append(Self.count(favouriteArtistIDs.count, "artist")) }
        if things.isEmpty, !playlists.isEmpty { things.append(Self.count(playlists.count, "playlist")) }
        let remembered = rememberedCount
        if things.isEmpty {
            return remembered > 0 ? "Remember \(remembered) Missing" : "Nothing to Import"
        }
        let list = Self.join(things)
        return remembered > 0 ? "Import \(list), remember \(remembered) missing" : "Import \(list)"
    }

    /// The line under the confirm when it only remembers and playlists are among what is remembered
    /// (every playlist waits): nil when anything is written now.
    public var waitNote: String? {
        guard playlists.isEmpty, favouriteSongIDs.isEmpty, favouriteAlbumIDs.isEmpty, favouriteArtistIDs.isEmpty else { return nil }
        switch remember.filter({ $0.kind == .playlist }).count {
        case 0: return nil
        case 1: return "No playlist will be made now. It waits for its missing songs."
        default: return "No playlists will be made now. They wait for their missing songs."
        }
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    static func join(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}
