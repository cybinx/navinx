import Foundation
import Testing
@testable import ImportKit

// N109: an arrived song that already stands at its place isn't added again. Made-up names only.

private actor KeptPlaylist: ImportWriter {
    var songs: [String]
    var writes = 0
    init(_ songs: [String]) { self.songs = songs }

    func ownedPlaylistNames() async throws -> [String] { [] }
    func createPlaylist(name: String, songIDs: [String]) async throws -> String { "new" }
    func playlistSongIDs(_ playlistID: String) async throws -> [String] { songs }
    func setPlaylistSongs(_ playlistID: String, songIDs: [String]) async throws { songs = songIDs; writes += 1 }
    func favourite(songIDs: [String], albumIDs: [String], artistIDs: [String]) async throws {}
    nonisolated func describe(_ error: any Error) -> String { "No answer" }
}

@Suite struct AlreadyThereTests {
    /// Source a M N b L; M, N and L missing at the import.
    private static func entry(_ title: String, _ position: Int, _ anchor: MissingAnchor?, found: String? = nil) -> MissingEntry {
        MissingEntry(title: title, artist: "Mara Vell", position: position, foundID: found, anchor: anchor)
    }

    private static func list(_ entries: [MissingEntry]) -> MissingList {
        MissingList(groups: [MissingGroup(kind: .playlist, name: "Road Trip", source: .spotifyDataDownload, waits: false, playlistID: "p1", entries: entries)])
    }

    @Test func twoDevicesAddTheSameSongsOnce() async {
        let entries = [Self.entry("M", 1, .after("a"), found: "m"), Self.entry("N", 2, .after("a"), found: "n"), Self.entry("L", 4, .after("b"), found: "l")]
        var phone = Self.list(entries), other = Self.list(entries)
        let server = KeptPlaylist(["a", "b"])
        _ = await ImportWriting.run(&phone, writer: server)
        #expect(await server.songs == ["a", "m", "n", "b", "l"])
        _ = await ImportWriting.run(&other, writer: server)
        #expect(await server.songs == ["a", "m", "n", "b", "l"])
        #expect(other.isEmpty)
    }

    @Test func anotherDevicesSongsUnderOtherIDsAreSteppedOver() async {
        // The other device took "M" as another version (m2); this one knows only N, then N and L.
        var one = Self.list([Self.entry("M", 1, .after("a")), Self.entry("N", 2, .after("a"), found: "n"), Self.entry("L", 4, .after("b"))])
        let server = KeptPlaylist(["a", "m2", "n", "b"])
        let outcome = await ImportWriting.run(&one, writer: server)
        #expect(outcome.addedSongs == 0 && outcome.alreadyThereSongs == 1)
        #expect(await server.writes == 0)
        #expect(one.groups[0].entries.map(\.title) == ["M", "L"])
    }

    @Test func aSongTwiceOnPurposeStaysTwice() async {
        // Source x b x x: every x missing. Added once by each of two devices, never a third or fifth time.
        let entries = [Self.entry("X", 0, .start, found: "x"), Self.entry("X", 2, .after("b"), found: "x"), Self.entry("X", 3, .after("b"), found: "x")]
        var phone = Self.list(entries), other = Self.list(entries)
        let server = KeptPlaylist(["b"])
        _ = await ImportWriting.run(&phone, writer: server)
        #expect(await server.songs.filter { $0 == "x" }.count == 3)
        let after = await server.songs
        _ = await ImportWriting.run(&other, writer: server)
        #expect(await server.songs == after)

        // Source x c x: the second is there from the import, the first arrives and goes in.
        var first = Self.list([Self.entry("X", 0, .start, found: "x"), Self.entry("Y", 3, .after("x"))])
        let kept = KeptPlaylist(["c", "x"])
        #expect(await ImportWriting.run(&first, writer: kept).addedSongs == 1)
        #expect(await kept.songs == ["x", "c", "x"])

        // Source x x' (the same server song, only the second found at the import): both stay.
        var beside = Self.list([Self.entry("X", 0, .start, found: "x"), Self.entry("Y", 2, .after("x"))])
        let pair = KeptPlaylist(["x", "c"])
        #expect(await ImportWriting.run(&beside, writer: pair).addedSongs == 1)
        #expect(await pair.songs == ["x", "x", "c"])
    }

    @Test func aCopyAddedByHandElsewhereIsLeftAlone() async {
        // Added at the playlist's end by hand: the arrival still goes to its own place, and nothing is moved.
        var list = Self.list([Self.entry("M", 1, .after("a"), found: "m")])
        let server = KeptPlaylist(["a", "b", "m"])
        #expect(await ImportWriting.run(&list, writer: server).addedSongs == 1)
        #expect(await server.songs == ["a", "m", "b", "m"])
    }

    @Test func listsWithoutAnchorsGoByTheirPlace() async {
        // Source a M b N c, from before anchors were kept; both are there already, only N is known here.
        var list = Self.list([Self.entry("M", 1, nil), Self.entry("N", 3, nil, found: "n")])
        let server = KeptPlaylist(["a", "m", "b", "n", "c"])
        #expect(await ImportWriting.run(&list, writer: server).alreadyThereSongs == 1)
        #expect(await server.writes == 0)
    }

    @Test func theRestStillGoesIn() async {
        var list = Self.list([Self.entry("M", 1, .after("a"), found: "m"), Self.entry("N", 2, .after("a"), found: "n"), Self.entry("L", 4, .after("b"), found: "l")])
        let server = KeptPlaylist(["a", "m", "b"])
        let outcome = await ImportWriting.run(&list, writer: server)
        #expect(outcome.addedSongs == 2 && outcome.alreadyThereSongs == 1)
        #expect(await server.songs == ["a", "m", "n", "b", "l"])
    }

    /// Songs the page shows before the server has them answer for nothing: the arrival goes in.
    @Test func unconfirmedSongsDontCountAsThere() {
        let group = Self.list([Self.entry("M", 1, .after("a"))]).groups[0]
        let arrival = MissingAdding.chosen(songID: "m", title: "M", album: nil, for: group.entries[0], in: group)
        let settled = MissingAdding.settledAll([arrival], groups: [group], into: ["a", "m", "b"], trustsSongs: false)
        #expect(settled.alreadyThere.isEmpty && settled.added.count == 1 && settled.songIDs == ["a", "m", "m", "b"])
    }

    @Test func thePageKnowsItToo() {
        let group = Self.list([Self.entry("M", 1, .after("a"))]).groups[0]
        let arrival = MissingAdding.chosen(songID: "m", title: "M", album: nil, for: group.entries[0], in: group)
        #expect(MissingAdding.isThere(arrival, group: group, in: ["a", "m", "b"]))
        #expect(!MissingAdding.isThere(arrival, group: group, in: ["a", "b", "m"]))
        #expect(!MissingAdding.isThere(arrival, group: group, in: ["a"]))
        let settled = MissingAdding.settledAll([arrival], groups: [group], into: ["a", "m", "b"])
        #expect(settled.added.isEmpty && settled.alreadyThere.count == 1 && settled.songIDs == ["a", "m", "b"])
        #expect(MissingAdding.summary(added: 0, alreadyThere: 1, toReview: 0, stillMissing: 2) == "Nothing added, 1 already there, 2 still missing")
    }
}
