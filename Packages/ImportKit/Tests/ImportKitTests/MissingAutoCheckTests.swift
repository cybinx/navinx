import Foundation
import Testing
@testable import ImportKit

// N84: Check Again by itself (D332) and the Liked Songs page's grey rows (D333). Made-up names only.

private struct CountingSearch: ImportServerSearch {
    var songs: [CatalogSong] = []
    var fails = false
    let asked = Asked()

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var queries: [String] = []
        func add(_ query: String) { lock.withLock { queries.append(query) } }
        var count: Int { lock.withLock { queries.count } }
    }

    func search(_ query: String) async throws -> CatalogBatch {
        asked.add(query)
        if fails { throw URLError(.notConnectedToInternet) }
        let words = Set(query.split(separator: " ").map(String.init))
        return CatalogBatch(songs: songs.filter { song in
            !words.isDisjoint(with: ImportNames.words(ImportNames.fold(song.title)).split(separator: " ").map(String.init))
        })
    }
}

private enum Made {
    static let sure = MissingEntry(title: "Paper Boats", artist: "Mara Vell", album: "Harbour", duration: 200, position: 1, anchor: .after("s0"))
    static let close = MissingEntry(title: "Night Swim", artist: "Mara Vell", album: "Harbour", duration: 180, position: 2, anchor: .after("s0"))
    static let still = MissingEntry(title: "Nowhere Yet", artist: "Juno Park", position: 3, anchor: .after("s0"))

    static let playlist = MissingGroup(kind: .playlist, name: "Road Trip", source: .spotifyDataDownload, waits: false, playlistID: "pl1", entries: [sure, close, still])
    static let liked = MissingGroup(kind: .savedSongs, source: .spotifyDataDownload, waits: false, entries: [
        MissingEntry(title: "Paper Boats", artist: "Mara Vell", album: "Harbour", duration: 200, position: 4),
        MissingEntry(title: "Nowhere Yet", artist: "Juno Park", position: 9),
    ])

    /// On the server: Paper Boats as it is, and Night Swim only live (another version).
    static let server = CatalogIndex(songs: [
        CatalogSong(id: "a1", title: "Paper Boats", artists: ["Mara Vell"], album: "Harbour", duration: 200),
        CatalogSong(id: "a2", title: "Night Swim (Live)", artists: ["Mara Vell"], album: "Live at Sea", duration: 260),
    ], artists: [CatalogArtist(id: "r1", name: "Mara Vell")])
}

@Suite struct MissingAutoCheckTests {
    // MARK: What is written without asking

    @Test func sureArrivalsAreWrittenAndCloseOnesWait() {
        let list = MissingList(groups: [Made.playlist, Made.liked])
        let arrivals = list.arrivals(in: Made.server)
        #expect(arrivals.contains { $0.isClose })
        let outcome = MissingAutoCheck.outcome(of: list, arrivals: arrivals)
        // The playlist's Paper Boats in its place, the liked one liked; Night Swim (close) left as missing.
        #expect(outcome.writes.count == 2)
        #expect(outcome.writes.contains { if case .insert(_, "pl1", let songs) = $0 { songs.map(\.songID) == ["a1"] } else { false } })
        #expect(outcome.writes.contains { if case .favouriteSongs(_, let ids, _) = $0 { ids == ["a1"] } else { false } })
        let left = outcome.list.groups.flatMap(\.missing).map(\.title)
        #expect(left.contains("Night Swim") && left.contains("Nowhere Yet"))
        #expect(!left.contains("Paper Boats"))
    }

    @Test func aWaitingPartIsWrittenOnlyOnceComplete() {
        let waiting = MissingGroup(kind: .playlist, name: "Later", source: .spotifyDataDownload, waits: true, entries: MissingEntry.anchored([
            MissingEntry(title: "Paper Boats", artist: "Mara Vell", album: "Harbour", duration: 200, position: 0),
            MissingEntry(title: "Nowhere Yet", artist: "Juno Park", position: 1),
        ]))
        let list = MissingList(groups: [waiting])
        let first = MissingAutoCheck.outcome(of: list, arrivals: list.arrivals(in: Made.server))
        #expect(first.writes.isEmpty)
        // Kept as found, as the manual Check Again's Done keeps it.
        #expect(first.list.groups[0].entries.first { $0.title == "Paper Boats" }?.foundID == "a1")
        var index = Made.server
        index.add(songs: [CatalogSong(id: "a3", title: "Nowhere Yet", artists: ["Juno Park"])])
        let second = MissingAutoCheck.outcome(of: first.list, arrivals: first.list.arrivals(in: index))
        #expect(second.writes == [.create(group: waiting.id, name: "Later", songIDs: ["a1", "a3"], entryIDs: waiting.entries.map(\.id))])
    }

    @Test func entriesTakenMeanwhileAreLeftAlone() {
        let list = MissingList(groups: [Made.playlist])
        let arrivals = list.arrivals(in: Made.server)
        var now = list
        now.remove(entry: Made.sure.id)
        #expect(MissingAutoCheck.taken(arrivals, on: now).isEmpty)
        #expect(MissingAutoCheck.outcome(of: now, arrivals: arrivals).writes.isEmpty)
    }

    @Test func albumsAndArtistsAreFavourited() {
        let albums = MissingGroup(kind: .albums, source: .spotifyDataDownload, waits: false, entries: [MissingEntry(title: "Harbour", artist: "Mara Vell", position: 0)])
        let artists = MissingGroup(kind: .artists, source: .spotifyDataDownload, waits: false, entries: [MissingEntry(title: "Mara Vell", artist: "", position: 0)])
        let list = MissingList(groups: [albums, artists])
        let index = CatalogIndex(albums: [CatalogAlbum(id: "al1", title: "Harbour", artists: ["Mara Vell"])], artists: [CatalogArtist(id: "r1", name: "Mara Vell")])
        let outcome = MissingAutoCheck.outcome(of: list, arrivals: list.arrivals(in: index))
        #expect(Set(outcome.writes.map(\.count)) == [1])
        #expect(outcome.writes.contains { if case .favouriteAlbums(_, ["al1"], _) = $0 { true } else { false } })
        #expect(outcome.writes.contains { if case .favouriteArtists(_, ["r1"], _) = $0 { true } else { false } })
    }

    // MARK: When it runs, and how much it asks

    @Test func nothingRunsForAnEmptyList() {
        let plan = MissingAutoCheck.plan(.init(), list: MissingList(), stamp: "t|10", librarySynced: .now)
        #expect(!plan.runs && !plan.searches)
        #expect(!MissingAutoCheck.asksStamp(.init(), list: MissingList(), now: .now))
    }

    @Test func aChangedLibrarySearchesAndASyncAloneMatchesTheSavedLibrary() {
        let list = MissingList(groups: [Made.playlist])
        let synced = Date(timeIntervalSince1970: 1000)
        var state = MissingAutoCheck.State()
        state.stamp = "t1|10"
        state.librarySynced = synced
        // Nothing new: no run.
        let same = MissingAutoCheck.plan(state, list: list, stamp: "t1|10", librarySynced: synced)
        #expect(!same.runs)
        // The library synced since: a run against it, no searches.
        let synced2 = MissingAutoCheck.plan(state, list: list, stamp: "t1|10", librarySynced: synced.addingTimeInterval(60))
        #expect(synced2.runs && !synced2.searches)
        // A new scan on the server: searches, from the start.
        state.cursor = 7
        let changed = MissingAutoCheck.plan(state, list: list, stamp: "t2|12", librarySynced: synced)
        #expect(changed.runs && changed.searches && changed.state.cursor == 0 && changed.state.stamp == "t2|12")
        // No stamp (no answer, or scanning): nothing changes.
        let unknown = MissingAutoCheck.plan(state, list: list, stamp: nil, librarySynced: synced)
        #expect(!unknown.runs)
    }

    @Test func theStampIsAskedAtMostOnceAMinute() {
        let list = MissingList(groups: [Made.playlist])
        var state = MissingAutoCheck.State()
        let now = Date(timeIntervalSince1970: 5000)
        #expect(MissingAutoCheck.asksStamp(state, list: list, now: now))
        state.stampChecked = now
        #expect(!MissingAutoCheck.asksStamp(state, list: list, now: now.addingTimeInterval(30)))
        #expect(MissingAutoCheck.asksStamp(state, list: list, now: now.addingTimeInterval(61)))
    }

    @Test func aBigListIsSearchedAWindowARun() async {
        let entries = (0..<5).map { MissingEntry(title: "Song \($0) Unheard", artist: "Juno Park", position: $0, anchor: .start) }
        let list = MissingList(groups: [MissingGroup(kind: .playlist, name: "Long", source: .spotifyDataDownload, waits: false, playlistID: "pl9", entries: entries)])
        let search = CountingSearch(songs: [CatalogSong(id: "x4", title: "Song 4 Unheard", artists: ["Juno Park"])])
        let first = await MissingAutoCheck.arrivals(of: list, savedLibrary: CatalogIndex(), search: search, cursor: 0, limit: 2, pause: .zero)
        #expect(search.asked.count == 2 && first.next == 2 && !first.finished && first.arrivals.isEmpty)
        let second = await MissingAutoCheck.arrivals(of: list, savedLibrary: CatalogIndex(), search: search, cursor: first.next, limit: 2, pause: .zero)
        #expect(search.asked.count == 4 && second.next == 4 && !second.finished)
        let third = await MissingAutoCheck.arrivals(of: list, savedLibrary: CatalogIndex(), search: search, cursor: second.next, limit: 2, pause: .zero)
        #expect(search.asked.count == 5 && third.finished && third.next == 0)
        #expect(third.arrivals.map(\.foundID) == ["x4"])
    }

    @Test func anUnansweredWindowIsTriedAgain() async {
        let list = MissingList(groups: [Made.playlist])
        let result = await MissingAutoCheck.arrivals(of: list, savedLibrary: CatalogIndex(), search: CountingSearch(fails: true), cursor: 0, limit: 10, pause: .zero)
        #expect(result.next == 0 && !result.finished && result.arrivals.isEmpty)
    }

    @Test func theSavedLibraryAloneAsksNothing() async {
        let list = MissingList(groups: [Made.playlist])
        let result = await MissingAutoCheck.arrivals(of: list, savedLibrary: Made.server, search: nil, cursor: 0)
        #expect(result.arrivals.contains { $0.foundID == "a1" && !$0.isClose })
    }

    @Test func whatWasAddedIsCountedFromTheFirstAdd() {
        var state = MissingAutoCheck.State()
        let day = Date(timeIntervalSince1970: 86_400)
        state.record(added: 0, at: day)
        #expect(state.added == 0 && state.addedSince == nil && state.lastRun == day)
        state.record(added: 3, at: day.addingTimeInterval(10))
        state.record(added: 2, at: day.addingTimeInterval(20))
        #expect(state.added == 5 && state.addedSince == day.addingTimeInterval(10))
        let saved = try? JSONDecoder().decode(MissingAutoCheck.State.self, from: JSONEncoder().encode(state))
        #expect(saved == state)
    }

    // MARK: Liked Songs (D333)

    @Test func likedSongsRowsAreOnePerSongAndSkipWaitingParts() {
        var second = Made.liked
        second.id = UUID()
        second.entries = [MissingEntry(title: "paper boats", artist: "mara vell", album: "harbour", position: 0)]
        let waiting = MissingGroup(kind: .savedSongs, source: .appleMusic, waits: true, entries: [MissingEntry(title: "Held Back", artist: "Juno Park", position: 0)])
        let list = MissingList(groups: [Made.playlist, Made.liked, second, waiting])
        let rows = MissingLiked.rows(list)
        #expect(rows.map(\.entry.title) == ["Paper Boats", "Nowhere Yet"])
        #expect(rows[0].entryIDs.count == 2)
        var after = list
        after.liked(Set(rows[0].entryIDs))
        #expect(MissingLiked.rows(after).map(\.entry.title) == ["Nowhere Yet"])
        // The playlist's own Paper Boats stays.
        #expect(after.groups.contains { $0.kind == .playlist && $0.entries.contains { $0.title == "Paper Boats" } })
        #expect(MissingPlacement.countText(rows.count) == "2 missing")
    }
}
