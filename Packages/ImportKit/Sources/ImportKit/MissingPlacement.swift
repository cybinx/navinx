import Foundation

/// A playlist's remembered songs on its own page (C79): greyed rows among the playlist's songs, each at
/// its place. The playlist's songs stay exactly as the server sent them; the page only shows these
/// beside them. Pure: from the page's songs and the Missing Music list.
public enum MissingPlacement {
    /// A row of the page, in order: one of the playlist's songs (its index in the server's list), or a
    /// remembered one.
    public enum Row: Sendable, Hashable {
        case song(Int)
        case missing(MissingEntry)
    }

    /// The list's groups for this playlist: made on the server (matched by its ID, never by name). A
    /// playlist that waits isn't made yet, so it has none.
    public static func groups(in list: MissingList, playlistID: String) -> [MissingGroup] {
        list.groups.filter { $0.kind == .playlist && !$0.waits && $0.playlistID == playlistID && !$0.entries.isEmpty }
    }

    /// Whether the page shows them: in its normal mode only (not while selecting or reordering), not
    /// while a filter is typed, not offline, and not when switched off for this playlist.
    public static func shows(isNormalMode: Bool, isFiltering: Bool, isOnline: Bool, isSwitchedOn: Bool) -> Bool {
        isNormalMode && !isFiltering && isOnline && isSwitchedOn
    }

    /// The playlist's songs and its remembered ones, in order. A remembered song comes after its anchor
    /// (the first time that song is in the playlist), first for the start; with its anchor gone, by its
    /// place in the source; one saved before anchors were kept isn't shown (where it goes can't be told
    /// once the playlist has changed). Several after the same song keep the source's order.
    public static func rows(songIDs: [String], groups: [MissingGroup]) -> [Row] {
        let first = firstIndexes(songIDs)
        var bySlot: [Int: [MissingEntry]] = [:]
        for group in groups {
            let positions = missingPositions(group)
            for entry in group.entries where entry.anchor != nil {
                bySlot[slot(of: entry, missingPositions: positions, firstIndex: first, count: songIDs.count), default: []].append(entry)
            }
        }
        guard !bySlot.isEmpty else { return songIDs.indices.map(Row.song) }
        var rows: [Row] = []
        rows.reserveCapacity(songIDs.count + bySlot.values.reduce(0) { $0 + $1.count })
        for index in 0...songIDs.count {
            if let entries = bySlot[index] {
                rows += entries.sorted { $0.position < $1.position }.map(Row.missing)
            }
            if index < songIDs.count { rows.append(.song(index)) }
        }
        return rows
    }

    /// How many remembered songs the page shows.
    public static func shownCount(_ rows: [Row]) -> Int {
        rows.reduce(0) { count, row in if case .missing = row { count + 1 } else { count } }
    }

    /// The header's quieter count: "28 missing"; nil for none.
    public static func countText(_ count: Int) -> String? {
        count > 0 ? "\(count) missing" : nil
    }

    /// The playlist's songs with the arrivals in their places, and what became of each.
    public struct Settled: Sendable, Hashable {
        public var songIDs: [String]
        /// The ones put in now.
        public var added: [PlacedSong] = []
        /// The ones that already stood at their place, so nothing was put in for them (N109).
        public var alreadyThere: [PlacedSong] = []
    }

    /// The playlist's songs with these arrivals in their places, each placed as its row was shown: after
    /// its anchor, else by its place in the source (lists saved before anchors were kept: the position
    /// rule, clamped). An arrival placed first becomes the anchor of the next ones that shared its own.
    ///
    /// One that already stands at its place isn't put in again (N109, D410): another device with the same
    /// list put it there, or an earlier write did whose answer never came.
    public static func settling(_ arrivals: [PlacedSong], group original: MissingGroup, into current: [String], trustsSongs: Bool = true) -> Settled {
        var result = Settled(songIDs: current)
        // The songs this run has settled, by place: one copy never answers for two arrivals.
        var settled = current.map { _ in false }
        var group = original
        var positions = missingPositions(group)
        for arrival in arrivals.sorted(by: { $0.position < $1.position }) {
            let entry = group.entries.first { $0.id == arrival.entryID }
                ?? MissingEntry(id: arrival.entryID, title: "", artist: "", position: arrival.position)
            let place = slot(of: entry, missingPositions: positions, firstIndex: firstIndexes(result.songIDs), count: result.songIDs.count)
            if trustsSongs, let there = standing(arrival.songID, entry: entry, at: place, group: group, original: original, missingPositions: positions, in: result.songIDs, settled: settled) {
                settled[there] = true
                result.alreadyThere.append(arrival)
            } else {
                result.songIDs.insert(arrival.songID, at: place)
                settled.insert(true, at: place)
                result.added.append(arrival)
            }
            if let taken = positions.firstIndex(of: arrival.position) { positions.remove(at: taken) }
            group.moveAnchors(past: entry, to: arrival.songID)
        }
        return result
    }

    /// Whether the song already stands at the entry's place in the playlist.
    static func isThere(_ songID: String, entry: MissingEntry, group: MissingGroup, in songIDs: [String]) -> Bool {
        let positions = missingPositions(group)
        let place = slot(of: entry, missingPositions: positions, firstIndex: firstIndexes(songIDs), count: songIDs.count)
        return standing(songID, entry: entry, at: place, group: group, original: group, missingPositions: positions, in: songIDs, settled: songIDs.map { _ in false }) != nil
    }

    /// Where the song stands at the entry's place already, if it does: right there, or after at most as
    /// many songs as are still remembered for just before it (another device may have added those, under
    /// IDs this list doesn't know). Never a song that a later entry stands after, nor past one: that is
    /// the source's own song, so a playlist that holds a song twice keeps both. Anywhere else in the
    /// playlist it is another copy (added by hand, or the source's other one) and doesn't count.
    private static func standing(
        _ songID: String, entry: MissingEntry, at place: Int, group: MissingGroup, original: MissingGroup,
        missingPositions: [Int], in songIDs: [String], settled: [Bool]
    ) -> Int? {
        let isAnchored = switch entry.anchor {
        case .start: true
        case .after(let id): songIDs.contains(id)
        case nil: false
        }
        let before = isAnchored
            ? group.entries.filter { $0.anchor == entry.anchor && $0.position < entry.position }.count
            : missingPositions.filter { $0 < entry.position }.count
        let own = original.entries.first { $0.id == entry.id }?.anchor
        let known = Set(original.entries.compactMap { later -> String? in
            guard later.position > entry.position, later.anchor != own, case .after(let id)? = later.anchor else { return nil }
            return id
        })
        for index in place..<max(place, min(place + before + 1, songIDs.count)) {
            if known.contains(songIDs[index]) || settled[index] { return nil }
            if songIDs[index] == songID { return index }
        }
        return nil
    }

    /// The number of the playlist's songs that come before the entry.
    static func slot(of entry: MissingEntry, missingPositions: [Int], firstIndex: [String: Int], count: Int) -> Int {
        switch entry.anchor {
        case .start: return 0
        case .after(let id):
            if let index = firstIndex[id] { return index + 1 }
            fallthrough
        case nil:
            // The position rule: the made playlist held the source's songs minus the missing ones.
            let before = missingPositions.filter { $0 < entry.position }.count
            return min(max(entry.position - before, 0), count)
        }
    }

    static func missingPositions(_ group: MissingGroup) -> [Int] {
        (group.entries.map(\.position) + group.gaps).sorted()
    }

    static func firstIndexes(_ songIDs: [String]) -> [String: Int] {
        var first: [String: Int] = [:]
        for (index, id) in songIDs.enumerated() where first[id] == nil { first[id] = index }
        return first
    }
}

/// One remembered song, checked and added from its playlist's page (C79): the same matching as Check
/// Again, for that song alone.
public enum MissingAdding {
    public enum Answer: Sendable, Hashable {
        /// On the server, surely: added at once.
        case arrived(Arrival)
        /// Another version is on the server: asked first.
        case close(Arrival)
        /// Not on the server yet.
        case notYet
        /// The server didn't answer.
        case notChecked
    }

    /// The list's entries the server holds now, against the saved library and then the server's search
    /// (Check Again's matching).
    public static func arrivals(
        of list: MissingList,
        savedLibrary: CatalogIndex,
        search: (any ImportServerSearch)?,
        pause: Duration = .milliseconds(40),
        progress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async -> (arrivals: [Arrival], report: MatchReport) {
        let report = await ImportMatching.run(list.work, savedLibrary: savedLibrary, search: search, pause: pause, progress: progress)
        return (list.arrivals(from: report), report)
    }

    /// Whether one entry has arrived. One already found (a write that failed earlier) is there.
    public static func check(
        _ entry: MissingEntry,
        in group: MissingGroup,
        savedLibrary: CatalogIndex = CatalogIndex(),
        search: (any ImportServerSearch)?
    ) async -> Answer {
        if let found = entry.foundID {
            return .arrived(Arrival(group: group.id, entry: entry, foundID: found, foundTitle: entry.title, foundAlbum: entry.album, reason: .sameSong, isClose: false))
        }
        var alone = group
        alone.entries = [entry]
        let (arrivals, report) = await arrivals(of: MissingList(groups: [alone]), savedLibrary: savedLibrary, search: search, pause: .zero)
        if let arrival = arrivals.first { return arrival.isClose ? .close(arrival) : .arrived(arrival) }
        return report.songs[entry.asSong] == .missing(.notChecked) ? .notChecked : .notYet
    }

    /// The page's songs with the arrival in its place, and where it went.
    public static func placed(_ arrival: Arrival, group: MissingGroup, into songIDs: [String]) -> (songIDs: [String], index: Int) {
        let entry = group.entries.first { $0.id == arrival.entry.id } ?? arrival.entry
        let index = MissingPlacement.slot(
            of: entry, missingPositions: MissingPlacement.missingPositions(group),
            firstIndex: MissingPlacement.firstIndexes(songIDs), count: songIDs.count
        )
        var placed = songIDs
        placed.insert(arrival.foundID, at: index)
        return (placed, index)
    }

    /// Whether the arrival already stands at its place in the page's songs (N109): it is only taken off
    /// the list then, not added again.
    public static func isThere(_ arrival: Arrival, group: MissingGroup, in songIDs: [String]) -> Bool {
        let entry = group.entries.first { $0.id == arrival.entry.id } ?? arrival.entry
        return MissingPlacement.isThere(arrival.foundID, entry: entry, group: group, in: songIDs)
    }

    /// Writes the playlist with it in place. On success the caller takes the entry off the list
    /// (`MissingList.added`); a failure (the playlist gone, no answer) changes nothing and throws.
    public static func add(playlistID: String, songIDs: [String], writer: some ImportWriter) async throws {
        try await writer.setPlaylistSongs(playlistID, songIDs: songIDs)
    }
}

/// The ⋯ menu's "Show Missing Songs", per account and playlist, on this phone; on unless switched off.
public struct MissingRowsSwitch {
    public static let key = "import_missing_rows_off"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func isOn(account: String, playlistID: String) -> Bool {
        !off.contains(Self.mark(account, playlistID))
    }

    public func set(_ on: Bool, account: String, playlistID: String) {
        var marks = off
        if on { marks.remove(Self.mark(account, playlistID)) } else { marks.insert(Self.mark(account, playlistID)) }
        defaults.set(marks.sorted(), forKey: Self.key)
    }

    private var off: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    private static func mark(_ account: String, _ playlistID: String) -> String { "\(account)|\(playlistID)" }
}
