import Foundation
import Testing
@testable import ImportKit

// C79: a playlist's missing songs greyed on its page. Made-up names only.

private struct StandInSearch: ImportServerSearch {
    var songs: [CatalogSong] = []
    var fails = false

    func search(_ query: String) async throws -> CatalogBatch {
        if fails { throw URLError(.notConnectedToInternet) }
        let words = Set(query.split(separator: " ").map(String.init))
        return CatalogBatch(songs: songs.filter { song in
            !words.isDisjoint(with: ImportNames.words(ImportNames.fold(song.title)).split(separator: " ").map(String.init))
        })
    }
}

private actor StandInWriter: ImportWriter {
    var songs: [String: [String]]
    init(songs: [String: [String]]) { self.songs = songs }

    func ownedPlaylistNames() async throws -> [String] { [] }
    func createPlaylist(name: String, songIDs: [String]) async throws -> String { "new" }
    func playlistSongIDs(_ playlistID: String) async throws -> [String] {
        guard let list = songs[playlistID] else { throw URLError(.fileDoesNotExist) }
        return list
    }
    func setPlaylistSongs(_ playlistID: String, songIDs: [String]) async throws {
        guard songs[playlistID] != nil else { throw URLError(.fileDoesNotExist) }
        songs[playlistID] = songIDs
    }
    func favourite(songIDs: [String], albumIDs: [String], artistIDs: [String]) async throws {}
    func of(_ id: String) -> [String]? { songs[id] }
    nonisolated func describe(_ error: any Error) -> String { "Not found" }
}

/// Source: F, s0, M2, M3, s1, s2, L, s3 (F, M2, M3 and L missing); the server's playlist s0 s1 s2 s3.
private enum Road {
    static let first = MissingEntry(title: "First Light", artist: "Mara Vell", album: "Dawn", position: 0, anchor: .start)
    static let second = MissingEntry(title: "Second Wind", artist: "Mara Vell", album: "Dawn", position: 2, anchor: .after("s0"))
    static let third = MissingEntry(title: "Third Rail", artist: "Mara Vell", album: "Dawn", position: 3, anchor: .after("s0"))
    static let late = MissingEntry(title: "Late Train", artist: "Juno Park", album: "Rope", position: 6, anchor: .after("s2"))

    static let group = MissingGroup(kind: .playlist, name: "Road Trip", source: .spotifyDataDownload, waits: false, playlistID: "pl1", entries: [first, second, third, late])

    static func shown(_ rows: [MissingPlacement.Row], songs: [String]) -> [String] {
        rows.map { row in
            switch row {
            case .song(let index): songs[index]
            case .missing(let entry): entry.title
            }
        }
    }
}

@Suite struct MissingRowsTests {
    @Test func anchorsAreWrittenAtImport() {
        let library = ImportedLibrary(
            source: .spotifyDataDownload,
            playlists: [ImportedPlaylist(id: "p1", name: "Road Trip", songs: [
                ImportedSong(title: "First Light", artist: "Mara Vell"),
                ImportedSong(title: "Anchor", artist: "Juno Park", album: "Rope"),
                ImportedSong(title: "Second Wind", artist: "Mara Vell"),
                ImportedSong(title: "Third Rail", artist: "Mara Vell"),
            ])],
            savedSongs: [], albums: [], artists: []
        )
        let index = CatalogIndex(songs: [CatalogSong(id: "s4", title: "Anchor", artists: ["Juno Park"], album: "Rope")], artists: [CatalogArtist(id: "r1", name: "Juno Park")])
        let selection = ImportSelection(everythingIn: library)
        let review = ImportReview(library: library, selection: selection, report: MatchReport(work: selection.work(in: library), index: index))
        let plan = review.plan(choices: [.playlist("p1"): .importNow], ownedPlaylistNames: [])
        #expect(plan.playlists[0].missing.map(\.anchor) == [.start, .after("s4"), .after("s4")])
    }

    @Test func greysStandAfterTheirNeighbours() {
        let songs = ["s0", "s1", "s2", "s3"]
        let rows = MissingPlacement.rows(songIDs: songs, groups: [Road.group])
        #expect(Road.shown(rows, songs: songs) == ["First Light", "s0", "Second Wind", "Third Rail", "s1", "s2", "Late Train", "s3"])
        #expect(MissingPlacement.shownCount(rows) == 4)
        // The playlist's songs keep their own indexes, in order.
        #expect(rows.compactMap { if case .song(let index) = $0 { index } else { nil } } == [0, 1, 2, 3])
        // Moved songs take their greys with them.
        let moved = ["s2", "s0", "s1", "s3"]
        #expect(Road.shown(MissingPlacement.rows(songIDs: moved, groups: [Road.group]), songs: moved) == ["First Light", "s2", "Late Train", "s0", "Second Wind", "Third Rail", "s1", "s3"])
    }

    @Test func anAnchorGoneFallsBackToThePlace() {
        // s0 removed: Second Wind and Third Rail go by the source's place (after F and s0, both off the
        // server's list now), clamped.
        let songs = ["s1", "s2", "s3"]
        let rows = MissingPlacement.rows(songIDs: songs, groups: [Road.group])
        #expect(Road.shown(rows, songs: songs) == ["First Light", "s1", "Second Wind", "Third Rail", "s2", "Late Train", "s3"])
    }

    @Test func entriesSavedWithoutAnchorsArentShown() {
        var group = Road.group
        for index in group.entries.indices { group.entries[index].anchor = nil }
        // Unedited or edited: where they go can't be told, so only Missing Music shows them.
        #expect(MissingPlacement.rows(songIDs: ["s0", "s1", "s2", "s3"], groups: [group]) == [.song(0), .song(1), .song(2), .song(3)])
        #expect(MissingPlacement.rows(songIDs: ["s3", "s0"], groups: [group]) == [.song(0), .song(1)])
    }

    @Test func onlyTheMadePlaylistByItsID() {
        var waiting = Road.group
        waiting.id = UUID()
        waiting.waits = true
        waiting.playlistID = nil
        var other = Road.group
        other.id = UUID()
        other.playlistID = "pl2"
        let list = MissingList(groups: [Road.group, waiting, other])
        #expect(MissingPlacement.groups(in: list, playlistID: "pl1").map(\.id) == [Road.group.id])
        #expect(MissingPlacement.groups(in: list, playlistID: "Road Trip").isEmpty)
    }

    @Test func hiddenWhenSelectingReorderingFilteringOfflineOrOff() {
        #expect(MissingPlacement.shows(isNormalMode: true, isFiltering: false, isOnline: true, isSwitchedOn: true))
        #expect(!MissingPlacement.shows(isNormalMode: false, isFiltering: false, isOnline: true, isSwitchedOn: true))
        #expect(!MissingPlacement.shows(isNormalMode: true, isFiltering: true, isOnline: true, isSwitchedOn: true))
        #expect(!MissingPlacement.shows(isNormalMode: true, isFiltering: false, isOnline: false, isSwitchedOn: true))
        #expect(!MissingPlacement.shows(isNormalMode: true, isFiltering: false, isOnline: true, isSwitchedOn: false))
    }

    @Test func theHeadersCount() {
        #expect(MissingPlacement.countText(0) == nil)
        #expect(MissingPlacement.countText(28) == "28 missing")
    }

    @Test func theSwitchIsOnUntilSwitchedOffPerPlaylist() throws {
        let defaults = try #require(UserDefaults(suiteName: "MissingRowsTests"))
        defaults.removePersistentDomain(forName: "MissingRowsTests")
        let memory = MissingRowsSwitch(defaults: defaults)
        #expect(memory.isOn(account: "a", playlistID: "pl1"))
        memory.set(false, account: "a", playlistID: "pl1")
        #expect(!memory.isOn(account: "a", playlistID: "pl1"))
        #expect(memory.isOn(account: "a", playlistID: "pl2"))
        #expect(memory.isOn(account: "b", playlistID: "pl1"))
        memory.set(true, account: "a", playlistID: "pl1")
        #expect(memory.isOn(account: "a", playlistID: "pl1"))
        defaults.removePersistentDomain(forName: "MissingRowsTests")
    }

    @Test func aListSavedBeforeAnchorsStillLoads() throws {
        let old = #"""
        {"groups":[{"id":"6F1D7E2A-1111-4C3B-9A51-2D7C0E5B9A10","kind":"playlist","name":"Road Trip",
        "source":"spotifyDataDownload","waits":false,"playlistID":"pl1","gaps":[],"added":720000000,
        "entries":[{"id":"0B5A3C2D-2222-4E1F-8A90-1C2B3D4E5F60","title":"Second Wind","artist":"Mara Vell",
        "position":2}]}]}
        """#
        let list = try JSONDecoder().decode(MissingList.self, from: Data(old.utf8))
        #expect(list.groups[0].entries[0].anchor == nil)
        #expect(list.groups[0].entries[0].title == "Second Wind")
        // The new form keeps the start as an empty string and reads back the same.
        let again = try JSONDecoder().decode(MissingList.self, from: JSONEncoder().encode(MissingList(groups: [Road.group])))
        #expect(again.groups[0].entries.map(\.anchor) == [.start, .after("s0"), .after("s0"), .after("s2")])
        let text = try #require(String(data: JSONEncoder().encode(Road.first), encoding: .utf8))
        #expect(text.contains(#""anchor":"""#))
    }

    // MARK: The tap

    @Test func aTapFindsItSureCloseOrNotYet() async {
        let entry = Road.late
        let sure = await MissingAdding.check(entry, in: Road.group, search: StandInSearch(songs: [CatalogSong(id: "s9", title: "Late Train", artists: ["Juno Park"], album: "Rope")]))
        guard case .arrived(let arrival) = sure else { Issue.record("not sure: \(sure)"); return }
        #expect(arrival.foundID == "s9")
        let close = await MissingAdding.check(entry, in: Road.group, search: StandInSearch(songs: [CatalogSong(id: "s8", title: "Late Train (Live)", artists: ["Juno Park"], album: "Live")]))
        guard case .close(let other) = close else { Issue.record("not close: \(close)"); return }
        #expect(other.foundTitle == "Late Train (Live)")
        #expect(await MissingAdding.check(entry, in: Road.group, search: StandInSearch()) == .notYet)
        #expect(await MissingAdding.check(entry, in: Road.group, search: StandInSearch(fails: true)) == .notChecked)
    }

    @Test func anArrivalGoesInPlaceAndLeavesTheList() async throws {
        var list = MissingList(groups: [Road.group])
        let writer = StandInWriter(songs: ["pl1": ["s0", "s1", "s2", "s3"]])
        let found = MissingAdding.Answer.arrived(Arrival(group: Road.group.id, entry: Road.second, foundID: "s7", foundTitle: "Second Wind", reason: .sameSong, isClose: false))
        guard case .arrived(let arrival) = found else { return }
        let placed = MissingAdding.placed(arrival, group: list.groups[0], into: ["s0", "s1", "s2", "s3"])
        #expect(placed.index == 1)
        try await MissingAdding.add(playlistID: "pl1", songIDs: placed.songIDs, writer: writer)
        list.added(arrival)
        #expect(await writer.of("pl1") == ["s0", "s7", "s1", "s2", "s3"])
        #expect(list.groups[0].entries.map(\.title) == ["First Light", "Third Rail", "Late Train"])
        // Third Rail stood after the same song: it now follows the arrival.
        let rows = MissingPlacement.rows(songIDs: ["s0", "s7", "s1", "s2", "s3"], groups: list.groups)
        #expect(Road.shown(rows, songs: ["s0", "s7", "s1", "s2", "s3"]) == ["First Light", "s0", "s7", "Third Rail", "s1", "s2", "Late Train", "s3"])
    }

    @Test func aPlaylistGoneKeepsTheEntry() async {
        let list = MissingList(groups: [Road.group])
        let writer = StandInWriter(songs: [:])
        await #expect(throws: URLError.self) {
            try await MissingAdding.add(playlistID: "pl1", songIDs: ["s0", "s7"], writer: writer)
        }
        // Nothing was taken off the list: the caller adds it only on success.
        #expect(list.groups[0].entries.count == 4)
    }

    @Test func checkAgainPlacesTwoArrivalsAfterTheSameSongInOrder() async {
        var list = MissingList(groups: [Road.group])
        let writer = StandInWriter(songs: ["pl1": ["s2", "s0", "s1", "s3"]])
        list.take([
            Arrival(group: Road.group.id, entry: Road.second, foundID: "s7", foundTitle: "", reason: .sameSong, isClose: false),
            Arrival(group: Road.group.id, entry: Road.third, foundID: "s8", foundTitle: "", reason: .sameSong, isClose: false),
        ])
        let outcome = await ImportWriting.run(&list, writer: writer)
        #expect(outcome.addedSongs == 2)
        // After their neighbour s0 wherever it moved, in the source's order.
        #expect(await writer.of("pl1") == ["s2", "s0", "s7", "s8", "s1", "s3"])
    }
}
