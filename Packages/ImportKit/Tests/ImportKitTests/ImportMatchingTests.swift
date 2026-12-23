import Foundation
import Testing
@testable import ImportKit

// Made-up names only: no real listening data.

@Suite struct NameRuleTests {
    @Test func featuresMarksAndPunctuationGo() {
        #expect(ImportNames.titleKey("Paper Lanterns (feat. Someone Else)") == ImportNames.titleKey("paper lanterns"))
        #expect(ImportNames.titleKey("Paper Lanterns feat. Someone") == ImportNames.titleKey("Paper Lanterns"))
        #expect(ImportNames.titleKey("Paper Lanterns - Remastered 2011") == ImportNames.titleKey("Paper Lanterns"))
        #expect(ImportNames.titleMarks("Paper Lanterns - Remastered 2011") == [.remaster])
        #expect(ImportNames.titleMarks("Paper Lanterns (Live at the Hall)") == [.live])
        #expect(ImportNames.titleKey("Café Nights!") == ImportNames.titleKey("cafe nights"))
        #expect(ImportNames.titleKey("Rock & Roll Tide") == ImportNames.titleKey("Rock and Roll Tide"))
    }

    @Test func otherBracketsStayInTheName() {
        #expect(ImportNames.titleKey("(Never Mind) The Lantern") != ImportNames.titleKey("The Lantern"))
        #expect(ImportNames.titleKey("Harbour - Part 2") != ImportNames.titleKey("Harbour"))
    }

    @Test func albumsAndArtists() {
        #expect(ImportNames.albumKey("Harbour (Deluxe Edition)") == ImportNames.albumKey("Harbour"))
        #expect(ImportNames.albumMarks("Harbour (Deluxe Edition)") == [.edition])
        #expect(ImportNames.albumKey("Lantern - Single") == ImportNames.albumKey("Lantern"))
        #expect(ImportNames.artistKey("The Quiet Fields") == ImportNames.artistKey("Quiet Fields"))
        #expect(ImportNames.artistsMatch("Mara Vell & The Quiet Fields", ["Quiet Fields"]))
        #expect(ImportNames.artistsMatch("Mara Vell, Juno Park", ["Juno Park"]))
        #expect(!ImportNames.artistsMatch("Mara Vell", ["Juno Park"]))
    }
}

/// A small made-up server.
private enum Server {
    static let lanterns = CatalogSong(id: "s1", title: "Paper Lanterns", artists: ["The Quiet Fields"], album: "Harbour", duration: 200)
    static let lanternsLive = CatalogSong(id: "s2", title: "Paper Lanterns (Live)", artists: ["The Quiet Fields"], album: "Live at the Hall", duration: 230)
    static let tide = CatalogSong(id: "s3", title: "Low Tide", artists: ["The Quiet Fields"], album: "Best Of", duration: 180)
    static let anchor = CatalogSong(id: "s4", title: "Anchor", artists: ["Juno Park"], album: "Rope", duration: 150)
    static let harbour = CatalogAlbum(id: "a1", title: "Harbour", artists: ["The Quiet Fields"])
    static let fields = CatalogArtist(id: "r1", name: "The Quiet Fields")
    static let juno = CatalogArtist(id: "r2", name: "Juno Park")

    static var index: CatalogIndex {
        CatalogIndex(songs: [lanterns, lanternsLive, tide, anchor], albums: [harbour], artists: [fields, juno])
    }
}

@Suite struct SongMatchTests {
    @Test func theSameSongIsSure() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Paper Lanterns", artist: "Quiet Fields", album: "Harbour", duration: 201), in: Server.index)
        #expect(verdict == .sure(Server.lanterns, .sameSong))
    }

    @Test func aRemasterMarkOnTheSameAlbumIsSure() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Paper Lanterns - Remastered 2011", artist: "The Quiet Fields", album: "Harbour (Deluxe)"), in: Server.index)
        #expect(verdict.isSure)
        #expect(verdict.found == Server.lanterns)
    }

    @Test func theSameAlbumIsPreferred() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Paper Lanterns (Live)", artist: "The Quiet Fields", album: "Live at the Hall"), in: Server.index)
        #expect(verdict == .sure(Server.lanternsLive, .sameSong))
    }

    @Test func anotherVersionIsClose() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Low Tide (Acoustic)", artist: "The Quiet Fields"), in: Server.index)
        #expect(verdict == .close(Server.tide, .otherVersion(.acoustic)))
    }

    @Test func anotherAlbumsCutIsClose() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Low Tide", artist: "The Quiet Fields", album: "Seaside", duration: 190), in: Server.index)
        #expect(verdict == .close(Server.tide, .otherAlbum("Best Of")))
    }

    @Test func aClearlyDifferentLengthIsClose() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Anchor", artist: "Juno Park", album: "Rope", duration: 240), in: Server.index)
        #expect(verdict == .close(Server.anchor, .otherLength(90)))
    }

    @Test func noArtistGivenIsNeverSure() {
        let verdict = ImportMatcher.match(ImportedSong(title: "Anchor", artist: ""), in: Server.index)
        #expect(verdict == .close(Server.anchor, .noArtistGiven))
    }

    @Test func missingKeepsItsReason() {
        #expect(ImportMatcher.match(ImportedSong(title: "Anchor", artist: "Somebody Else"), in: Server.index) == .missing(.artistNotOnServer))
        #expect(ImportMatcher.match(ImportedSong(title: "Unwritten", artist: "Juno Park"), in: Server.index) == .missing(.notOnServer))
    }

    @Test func albumsAndArtists() {
        #expect(ImportMatcher.match(ImportedAlbum(title: "Harbour (Deluxe Edition)", artist: "Quiet Fields"), in: Server.index) == .sure(Server.harbour, .sameAlbum))
        #expect(ImportMatcher.match(ImportedAlbum(title: "Harbour (Live)", artist: "The Quiet Fields"), in: Server.index) == .close(Server.harbour, .otherVersion(.live)))
        #expect(ImportMatcher.match(ImportedAlbum(title: "Rope", artist: "Somebody Else"), in: Server.index) == .missing(.artistNotOnServer))
        #expect(ImportMatcher.match(ImportedArtist(name: "Quiet Fields"), in: Server.index) == .sure(Server.fields, .sameName))
        #expect(ImportMatcher.match(ImportedArtist(name: "Juno Park & Mara Vell"), in: Server.index) == .close(Server.juno, .partOfName))
        #expect(ImportMatcher.match(ImportedArtist(name: "Mara Vell"), in: Server.index) == .missing(.artistNotOnServer))
    }
}

/// A made-up search: what it holds, found by any word of the query.
private struct FakeSearch: ImportServerSearch {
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

@Suite struct MatchingRunTests {
    let arrived = CatalogSong(id: "s9", title: "New Arrival", artists: ["Juno Park"], album: "Rope")

    @Test func theSearchSettlesWhatTheSavedLibraryCant() async {
        let work = MatchWork(songs: [ImportedSong(title: "New Arrival", artist: "Juno Park", album: "Rope"), ImportedSong(title: "Anchor", artist: "Juno Park", album: "Rope")])
        let report = await ImportMatching.run(work, savedLibrary: Server.index, search: FakeSearch(songs: [arrived]), pause: .zero)
        #expect(report.songs[work.songs[0]] == .sure(arrived, .sameSong))
        #expect(report.songs[work.songs[1]] == .sure(Server.anchor, .sameSong))
        // Only the unsettled one was asked.
        #expect(report.searches == 1)
    }

    @Test func whatCantBeAskedSaysSo() async {
        let work = MatchWork(songs: [ImportedSong(title: "New Arrival", artist: "Juno Park"), ImportedSong(title: "Second", artist: "Juno Park")])
        let failing = await ImportMatching.run(work, savedLibrary: Server.index, search: FakeSearch(fails: true), pause: .zero)
        #expect(failing.songs[work.songs[0]] == .missing(.notChecked))
        #expect(failing.unchecked == 2)
        let capped = await ImportMatching.run(work, savedLibrary: Server.index, search: FakeSearch(songs: [arrived]), limit: 1, pause: .zero)
        #expect(capped.songs[work.songs[0]]?.isSure == true)
        #expect(capped.songs[work.songs[1]] == .missing(.notChecked))
    }
}

/// A made-up library: a playlist with one song missing, one whole, liked songs, an album and an artist.
private enum Source {
    static let lanterns = ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields", album: "Harbour")
    static let gone = ImportedSong(title: "Never Here", artist: "Mara Vell", album: "Elsewhere")
    static let tideAcoustic = ImportedSong(title: "Low Tide (Acoustic)", artist: "The Quiet Fields")
    static let anchor = ImportedSong(title: "Anchor", artist: "Juno Park", album: "Rope")

    static var library: ImportedLibrary {
        ImportedLibrary(
            source: .spotifyDataDownload,
            playlists: [
                ImportedPlaylist(id: "p1", name: "Road Trip", songs: [lanterns, gone, anchor]),
                ImportedPlaylist(id: "p2", name: "Calm", songs: [anchor, tideAcoustic]),
            ],
            savedSongs: [anchor, gone],
            albums: [ImportedAlbum(title: "Harbour", artist: "The Quiet Fields"), ImportedAlbum(title: "Elsewhere", artist: "Mara Vell")],
            artists: [ImportedArtist(name: "Juno Park")]
        )
    }

    static var review: ImportReview {
        let selection = ImportSelection(everythingIn: library)
        return ImportReview(library: library, selection: selection, report: MatchReport(work: selection.work(in: library), index: Server.index))
    }
}

@Suite struct PlanTests {
    @Test func closeMatchesWaitForAnAnswer() {
        var review = Source.review
        #expect(review.closeItems == [.song(Source.tideAcoustic)])
        #expect(review.found(Source.tideAcoustic) == nil)
        review.closeAnswers[.song(Source.tideAcoustic)] = false
        #expect(review.unansweredCloseCount == 0)
        #expect(review.missingReason(Source.tideAcoustic) == .refused)
        review.answerAll(true)
        #expect(review.found(Source.tideAcoustic) == Server.tide)
    }

    @Test func theStepCountsAndWaitsForEveryChoice() {
        var review = Source.review
        review.answerAll(true)
        let road = review.parts.first { $0.id == .playlist("p1") }!
        #expect(road.total == 3 && road.found == 2)
        #expect(road.missing.map(\.position) == [1])
        #expect(review.songTotals.total == 4)
        #expect(review.songTotals.found == 3)
        #expect(review.partsNeedingChoice == [.playlist("p1"), .savedSongs, .albums])
        #expect(!review.isReady([.playlist("p1"): .importNow, .savedSongs: .importNow]))
        #expect(review.isReady([.playlist("p1"): .importNow, .savedSongs: .importNow, .albums: .leaveOut]))
    }

    @Test func nothingIsWrittenOrDroppedWithoutItsChoice() {
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [:], ownedPlaylistNames: [])
        // "Calm" has nothing missing and is made; the parts with missing music are neither made nor remembered.
        #expect(plan.playlists.map(\.name) == ["Calm"])
        #expect(plan.favouriteSongIDs.isEmpty && plan.favouriteAlbumIDs.isEmpty)
        #expect(plan.remember.isEmpty)
        #expect(Set(plan.undecided) == [.playlist("p1"), .savedSongs, .albums])
        #expect(plan.favouriteArtistIDs == ["r2"])
    }

    @Test func importNowRemembersTheRest() {
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [.playlist("p1"): .importNow, .savedSongs: .importNow, .albums: .importNow], ownedPlaylistNames: [])
        let road = plan.playlists.first { $0.sourceID == "p1" }!
        #expect(road.songIDs == ["s1", "s4"])
        #expect(road.missing.map(\.title) == ["Never Here"])
        #expect(road.missing.map(\.position) == [1])
        #expect(plan.favouriteSongIDs == ["s4"])
        #expect(plan.favouriteAlbumIDs == ["a1"])
        #expect(plan.remember.map(\.kind) == [.savedSongs, .albums])
        // Never Here (a song, in two places) and Elsewhere (an album).
        #expect(plan.rememberedCount == 2)
        #expect(plan.songCount == 3)
        #expect(plan.confirmTitle == "Import 3 songs, 1 album and 1 artist, remember 2 missing")
    }

    @Test func waitMakesNothingAndKeepsItAll() {
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [.playlist("p1"): .wait, .savedSongs: .wait, .albums: .leaveOut], ownedPlaylistNames: [])
        #expect(!plan.playlists.contains { $0.sourceID == "p1" })
        let waiting = plan.remember.first { $0.kind == .playlist }!
        #expect(waiting.waits && waiting.playlistID == nil)
        #expect(waiting.entries.map(\.foundID) == ["s1", nil, "s4"])
        #expect(plan.favouriteSongIDs.isEmpty)
        #expect(plan.remember.contains { $0.kind == .savedSongs && $0.waits })
        #expect(plan.leftOut == [.albums])
        #expect(plan.favouriteAlbumIDs.isEmpty && !plan.remember.contains { $0.kind == .albums })
    }

    @Test func leaveOutForgetsIt() {
        var review = Source.review
        review.answerAll(false)
        let plan = review.plan(choices: [.playlist("p1"): .leaveOut, .playlist("p2"): .leaveOut, .savedSongs: .leaveOut, .albums: .leaveOut], ownedPlaylistNames: [])
        #expect(plan.playlists.isEmpty)
        #expect(plan.remember.isEmpty)
        #expect(plan.confirmTitle == "Import 1 artist")
    }

    @Test func aSameNamePlaylistGetsTheSourcesName() {
        #expect(ImportNaming.name(for: "Road Trip", source: .spotifyDataDownload, taken: ["road trip"]) == "Road Trip (Spotify)")
        #expect(ImportNaming.name(for: "Road Trip", source: .appleMusic, taken: ["road trip", "road trip (apple music)"]) == "Road Trip (Apple Music 2)")
        #expect(ImportNaming.name(for: "Calm", source: .appleMusic, taken: ["road trip"]) == "Calm")
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [.playlist("p1"): .importNow, .savedSongs: .leaveOut, .albums: .leaveOut], ownedPlaylistNames: ["ROAD TRIP"])
        #expect(plan.playlists.map(\.name) == ["Road Trip (Spotify)", "Calm"])
    }
}

/// A made-up server that records the writes.
private actor FakeWriter: ImportWriter {
    var playlists: [String: (name: String, songs: [String])] = [:]
    var favourites: [String] = []
    var failingNames: Set<String> = []
    var failsFavourites = false
    var owned: [String] = []
    private var next = 1

    init(failingNames: Set<String> = [], failsFavourites: Bool = false, owned: [String] = []) {
        self.failingNames = failingNames
        self.failsFavourites = failsFavourites
        self.owned = owned
    }

    func ownedPlaylistNames() async throws -> [String] { owned + playlists.values.map(\.name) }

    func createPlaylist(name: String, songIDs: [String]) async throws -> String {
        if failingNames.contains(name) { throw URLError(.timedOut) }
        let id = "pl\(next)"
        next += 1
        playlists[id] = (name, songIDs)
        return id
    }

    func playlistSongIDs(_ playlistID: String) async throws -> [String] { playlists[playlistID]?.songs ?? [] }
    func setPlaylistSongs(_ playlistID: String, songIDs: [String]) async throws { playlists[playlistID]?.songs = songIDs }

    func favourite(songIDs: [String], albumIDs: [String], artistIDs: [String]) async throws {
        if failsFavourites { throw URLError(.timedOut) }
        favourites += songIDs + albumIDs + artistIDs
    }

    func songs(of id: String) -> [String]? { playlists[id]?.songs }
    func favouritesSoFar() -> [String] { favourites }
    func allowEverything() { failingNames = []; failsFavourites = false }

    nonisolated func describe(_ error: any Error) -> String { "No answer" }
}

@Suite struct WritingTests {
    @Test func aFailureNeverLosesTheRest() async {
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [.playlist("p1"): .importNow, .savedSongs: .importNow, .albums: .importNow], ownedPlaylistNames: [])
        let writer = FakeWriter(failingNames: ["Road Trip"], failsFavourites: true)
        let (outcome, remember) = await ImportWriting.run(plan, writer: writer)
        #expect(outcome.madePlaylists.map(\.name) == ["Calm"])
        #expect(outcome.failures.map(\.part) == ["Road Trip", "Liked Songs", "Albums", "Artists"])
        #expect(ImportDoneHeading(outcome: outcome, remembered: remember).title == "Most of it is in.")
        // Road Trip is kept whole, its found songs with their IDs; the favourites are kept as found.
        var list = MissingList()
        list.add(remember)
        let road = list.groups.first { $0.kind == .playlist }!
        #expect(road.entries.map(\.foundID) == ["s1", nil, "s4"])
        #expect(list.groups.first { $0.kind == .savedSongs }!.entries.map(\.foundID) == ["s4", nil] || list.groups.first { $0.kind == .savedSongs }!.entries.map(\.foundID) == [nil, "s4"])
        // Check Again writes them once the server answers: Road Trip made with what is there.
        await writer.allowEverything()
        let again = await ImportWriting.run(&list, writer: writer)
        #expect(again.failures.isEmpty)
        #expect(again.madePlaylists.map(\.name) == ["Road Trip"])
        #expect(Set(await writer.favouritesSoFar()) == ["s4", "a1", "r2"])
        #expect(list.missingCount == 3)
        #expect(list.groups.first { $0.kind == .playlist }!.playlistID != nil)
    }

    @Test func checkAgainPutsASongBackAtItsOldPlace() async {
        var review = Source.review
        review.answerAll(true)
        let plan = review.plan(choices: [.playlist("p1"): .importNow, .savedSongs: .leaveOut, .albums: .leaveOut], ownedPlaylistNames: [])
        let writer = FakeWriter()
        let (_, remember) = await ImportWriting.run(plan, writer: writer)
        var list = MissingList()
        list.add(remember)
        #expect(list.missingCount == 1)
        let playlistID = list.groups[0].playlistID!
        #expect(await writer.songs(of: playlistID) == ["s1", "s4"])

        // "Never Here" arrives on the server.
        var index = Server.index
        #expect(list.arrivedCount(in: index) == 0)
        index.add(songs: [CatalogSong(id: "s7", title: "Never Here", artists: ["Mara Vell"], album: "Elsewhere")])
        #expect(list.arrivedCount(in: index) == 1)
        let arrivals = list.arrivals(in: index)
        // Nothing changes before the confirm.
        #expect(list.writes().isEmpty)
        list.take(arrivals)
        let outcome = await ImportWriting.run(&list, writer: writer)
        #expect(outcome.addedSongs == 1)
        #expect(await writer.songs(of: playlistID) == ["s1", "s7", "s4"])
        #expect(list.isEmpty)
    }

    @Test func placesHoldAfterARemoval() {
        // Source a b c d e; b and d missing, so the server has a c e. The user removes b; d arrives.
        let group = MissingGroup(kind: .playlist, source: .appleMusic, waits: false, playlistID: "x", entries: [
            MissingEntry(title: "b", artist: "A", position: 1),
            MissingEntry(title: "d", artist: "A", position: 3),
        ])
        var list = MissingList(groups: [group])
        list.remove(entry: group.entries[0].id)
        let placed = MissingList.placing([PlacedSong(entryID: group.entries[1].id, songID: "d", position: 3)], into: ["a", "c", "e"], missingPositions: list.missingPositions(of: group.id))
        #expect(placed == ["a", "c", "d", "e"])
        #expect(MissingList.placing([PlacedSong(entryID: UUID(), songID: "b", position: 1), PlacedSong(entryID: UUID(), songID: "d", position: 3)], into: ["a", "c", "e"], missingPositions: [1, 3]) == ["a", "b", "c", "d", "e"])
    }

    @Test func aWaitingPlaylistIsMadeOnlyWhenComplete() {
        let group = MissingGroup(kind: .playlist, name: "Road Trip", source: .spotifyDataDownload, waits: true, entries: [
            MissingEntry(title: "Paper Lanterns", artist: "The Quiet Fields", position: 0, foundID: "s1"),
            MissingEntry(title: "Never Here", artist: "Mara Vell", position: 1),
        ])
        var list = MissingList(groups: [group])
        #expect(list.writes().isEmpty)
        var index = Server.index
        index.add(songs: [CatalogSong(id: "s7", title: "Never Here", artists: ["Mara Vell"])])
        list.take(list.arrivals(in: index))
        #expect(list.writes() == [.create(group: group.id, name: "Road Trip", songIDs: ["s1", "s7"], entryIDs: group.entries.map(\.id))])
    }

    @Test func theListIsKeptPerAccountAndRemoved() throws {
        let directory = URL.temporaryDirectory.appending(path: "MissingListTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = MissingListStore(directory: directory)
        let list = MissingList(groups: [MissingGroup(kind: .albums, source: .appleMusic, waits: false, entries: [MissingEntry(title: "Elsewhere", artist: "Mara Vell", position: 0)])])
        try store.save(list, account: "profile-one")
        #expect(store.load(account: "profile-one") == list)
        #expect(store.load(account: "profile-two").isEmpty)
        #expect(list.sharedText().contains("Mara Vell\n  Elsewhere (album)"))
        var emptied = list
        emptied.removeAll()
        try store.save(emptied, account: "profile-one")
        #expect(!FileManager.default.fileExists(atPath: store.file(for: "profile-one").path()))
    }
}

/// The words when Wait means nothing is made now: under "Choose for All", under the confirm, on Done.
@Suite struct NothingMadeYetTests {
    /// The source without its artists (found, so always written): every part left has missing music
    /// once the close match is refused.
    static func review(acceptClose: Bool, kinds: Set<ImportKind>? = nil) -> ImportReview {
        let library = Source.library
        var selection = ImportSelection(everythingIn: library)
        selection.kinds = kinds ?? selection.kinds.subtracting([.artists])
        var review = ImportReview(library: library, selection: selection, report: MatchReport(work: selection.work(in: library), index: Server.index))
        review.answerAll(acceptClose)
        return review
    }

    static let allWait: [ImportGroup: MissingChoice] = [.playlist("p1"): .wait, .playlist("p2"): .wait, .savedSongs: .wait, .albums: .wait]

    @Test func allWaitSaysNoPlaylistsAreMade() async {
        let review = Self.review(acceptClose: false)
        #expect(review.waitPlaylistsNote == "no playlists are made now")
        let plan = review.plan(choices: Self.allWait, ownedPlaylistNames: [])
        #expect(plan.confirmTitle.hasPrefix("Remember "))
        #expect(plan.waitNote == "No playlists will be made now. They wait for their missing songs.")
        let (outcome, remember) = await ImportWriting.run(plan, writer: FakeWriter())
        #expect(outcome.wroteNothing)
        let heading = ImportDoneHeading(outcome: outcome, remembered: remember)
        #expect(heading.mark == .nothingMade)
        #expect(heading.title == "Nothing made yet.")
        #expect(heading.line == "2 playlists wait for their missing songs. Check Again on your Missing Music list makes them when they arrive.")
    }

    @Test func onePlaylistWaiting() async {
        let review = Self.review(acceptClose: false)
        var choices = Self.allWait
        choices[.playlist("p2")] = .leaveOut
        let plan = review.plan(choices: choices, ownedPlaylistNames: [])
        #expect(plan.waitNote == "No playlist will be made now. It waits for its missing songs.")
        let (outcome, remember) = await ImportWriting.run(plan, writer: FakeWriter())
        #expect(ImportDoneHeading(outcome: outcome, remembered: remember).line
                == "1 playlist waits for its missing songs. Check Again on your Missing Music list makes it when they arrive.")
    }

    @Test func onlyRememberedWithNoPlaylists() async {
        let review = Self.review(acceptClose: false, kinds: [.savedSongs, .albums])
        #expect(review.waitPlaylistsNote == nil)
        let plan = review.plan(choices: [.savedSongs: .wait, .albums: .wait], ownedPlaylistNames: [])
        #expect(plan.waitNote == nil)
        let (outcome, remember) = await ImportWriting.run(plan, writer: FakeWriter())
        let heading = ImportDoneHeading(outcome: outcome, remembered: remember)
        #expect(heading.mark == .nothingMade)
        #expect(heading.line == "Everything is kept on your Missing Music list. Check Again there when your server has more music.")
    }

    @Test func somethingWrittenIsIn() async {
        let review = Self.review(acceptClose: false)
        var choices = Self.allWait
        choices[.playlist("p1")] = .importNow
        // Mixed choices: no extra line.
        let plan = review.plan(choices: choices, ownedPlaylistNames: [])
        #expect(plan.waitNote == nil)
        let (outcome, remember) = await ImportWriting.run(plan, writer: FakeWriter())
        #expect(!outcome.wroteNothing)
        let heading = ImportDoneHeading(outcome: outcome, remembered: remember)
        #expect(heading.mark == .allIn && heading.title == "Your music is in." && heading.line == nil)
        let failed = await ImportWriting.run(plan, writer: FakeWriter(failingNames: ["Road Trip"]))
        // The one write there was failed: nothing is in (N109; it said "Most of it is in.").
        #expect(ImportDoneHeading(outcome: failed.outcome, remembered: failed.remember).title == "Nothing was imported.")
    }

    @Test func everyWriteFailingSaysNothingWasImported() async {
        let review = Self.review(acceptClose: false)
        var choices = Self.allWait
        choices[.playlist("p1")] = .importNow
        choices[.savedSongs] = .importNow
        choices[.albums] = .importNow
        let plan = review.plan(choices: choices, ownedPlaylistNames: [])
        let writer = FakeWriter(failingNames: ["Road Trip", "Calm"], failsFavourites: true)
        let (outcome, remember) = await ImportWriting.run(plan, writer: writer)
        #expect(outcome.wroteNothing && !outcome.failures.isEmpty)
        let heading = ImportDoneHeading(outcome: outcome, remembered: remember)
        #expect(heading.mark == .nothingIn)
        #expect(heading.title == "Nothing was imported.")
        #expect(heading.line == "Your server didn't take any of it. It's kept on your Missing Music list, so nothing is lost.")
        // As the page says: Check Again there writes them.
        var list = MissingList(groups: remember)
        await writer.allowEverything()
        #expect(await !ImportWriting.run(&list, writer: writer).wroteNothing)
    }

    @Test func aWholePlaylistIsMadeWhateverIsChosen() {
        // With the close match accepted "Calm" has nothing missing: Wait doesn't hold it back.
        let review = Self.review(acceptClose: true)
        #expect(review.waitPlaylistsNote == "playlists with missing songs aren't made now")
        let plan = review.plan(choices: [.playlist("p1"): .wait, .savedSongs: .wait, .albums: .wait], ownedPlaylistNames: [])
        #expect(plan.playlists.map(\.name) == ["Calm"])
        #expect(plan.waitNote == nil)
    }
}
