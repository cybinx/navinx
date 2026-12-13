import Foundation
import Testing
@testable import ImportKit

// C116: Choose from Server, Check Again on a playlist's page, and the list shared with the server's page.

private enum Made {
    static let first = MissingEntry(title: "Paper Lanterns (feat. Juno Park)", artist: "The Quiet Fields, Juno Park", album: "Harbour", duration: 201.4, position: 1, anchor: .after("a"))
    static let second = MissingEntry(title: "Low Tide - Remastered 2011", artist: "The Quiet Fields", position: 2, anchor: .after("a"))
    static let late = MissingEntry(title: "Anchor", artist: "Juno Park", position: 4, anchor: .after("b"))
    static let group = MissingGroup(kind: .playlist, name: "Road Trip", source: .spotifyDataDownload, waits: false, playlistID: "p1", entries: [first, second, late])
}

@Suite struct ChooseFromServerTests {
    @Test func thePickReplacesTheGreyRowAtItsPlace() {
        let arrival = MissingAdding.chosen(songID: "x", title: "Paper Lanterns", album: "Harbour", for: Made.first, in: Made.group)
        #expect(!arrival.isClose && arrival.foundID == "x" && arrival.entry == Made.first)
        let placed = MissingAdding.placed(arrival, group: Made.group, into: ["a", "b", "c"])
        #expect(placed.songIDs == ["a", "x", "b", "c"])
        // It leaves the list; the one that shared its neighbour now follows it.
        var list = MissingList(groups: [Made.group])
        list.added(arrival)
        #expect(list.groups[0].entries.map(\.title) == [Made.second.title, Made.late.title])
        #expect(list.groups[0].entries[0].anchor == .after("x"))
    }

    @Test func theSearchStartsFromTheTitleAndTheFirstArtist() {
        #expect(ImportNames.searchPrompt(title: "Paper Lanterns (feat. Juno Park)", artist: "The Quiet Fields, Juno Park") == "Paper Lanterns The Quiet Fields")
        #expect(ImportNames.searchPrompt(title: "Low Tide - Remastered 2011", artist: "The Quiet Fields & Juno Park") == "Low Tide The Quiet Fields")
        #expect(ImportNames.searchPrompt(title: "Juno Park - ANCHOR (Official Audio)", artist: "") == "Juno Park ANCHOR")
        #expect(ImportNames.searchPrompt(title: "(Never Mind) The Lantern", artist: "Mara Vell") == "(Never Mind) The Lantern Mara Vell")
    }
}

@Suite struct CheckAgainOnThePageTests {
    @Test func everySureArrivalGoesInAtOnceInItsPlace() {
        let one = MissingAdding.chosen(songID: "x", title: "", album: nil, for: Made.first, in: Made.group)
        let two = MissingAdding.chosen(songID: "y", title: "", album: nil, for: Made.second, in: Made.group)
        let three = MissingAdding.chosen(songID: "z", title: "", album: nil, for: Made.late, in: Made.group)
        #expect(MissingAdding.placedAll([two, three, one], groups: [Made.group], into: ["a", "b", "c"]) == ["a", "x", "y", "b", "z", "c"])
        #expect(MissingAdding.placedAll([], groups: [Made.group], into: ["a"]) == ["a"])
    }

    @Test func theResultIsShort() {
        #expect(MissingAdding.summary(added: 3, toReview: 2, stillMissing: 4) == "3 added, 2 to review, 4 still missing")
        #expect(MissingAdding.summary(added: 0, toReview: 0, stillMissing: 4) == "Nothing added, 4 still missing")
        #expect(MissingAdding.summary(added: 2, toReview: 0, stillMissing: 0) == "2 added")
    }
}

@Suite struct MissingShareTests {
    @Test func onlyPlaylistsMissingSongsAndOnlyTheirNames() throws {
        var found = Made.late
        found.foundID = "s9"
        let liked = MissingGroup(kind: .savedSongs, source: .spotifyDataDownload, waits: false, entries: [MissingEntry(title: "Liked", artist: "Someone", position: 0)])
        let waiting = MissingGroup(kind: .playlist, name: "Later", source: .playlistFile, waits: true, entries: [MissingEntry(title: "Soon", artist: "Mara Vell", position: 0)])
        var group = Made.group
        group.entries[2] = found
        let items = MissingShare.items(of: MissingList(groups: [group, liked, waiting]))
        #expect(items == [
            ["Road Trip", "Paper Lanterns (feat. Juno Park)", "The Quiet Fields, Juno Park", "Harbour", "201"],
            ["Road Trip", "Low Tide - Remastered 2011", "The Quiet Fields", "", "0"],
            ["Later", "Soon", "Mara Vell", "", "0"],
        ])
        let requests = MissingShare.requests(of: MissingList(groups: [group, liked, waiting]), round: "r")
        #expect(requests.count == 1)
        #expect(requests[0]["round"] == "r" && requests[0]["part"] == "1" && requests[0]["parts"] == "1")
        let decoded = try JSONDecoder().decode([[String]].self, from: Data(requests[0]["items"]!.utf8))
        #expect(decoded == items)
    }

    @Test func aLongListGoesInPartsAndAnEmptyOneStillSaysSo() throws {
        let entries = (0..<300).map { MissingEntry(title: "Song number \($0) with a fairly long title", artist: "Mara Vell", album: "Album", duration: 180, position: $0) }
        let list = MissingList(groups: [MissingGroup(kind: .playlist, name: "Big", source: .spotifyDataDownload, waits: false, playlistID: "p", entries: entries)])
        let requests = MissingShare.requests(of: list, round: "r", limit: 4_000)
        #expect(requests.count > 1)
        var all: [[String]] = []
        for request in requests {
            #expect(request["items"]!.utf8.count <= 4_000)
            #expect(request["parts"] == String(requests.count))
            all += try JSONDecoder().decode([[String]].self, from: Data(request["items"]!.utf8))
        }
        #expect(all == MissingShare.items(of: list))
        #expect(MissingShare.requests(of: MissingList(), round: "r") == [["round": "r", "part": "1", "parts": "1", "items": "[]"]])
    }
}
