@testable import AppCore
import SharedKit
import Testing
@testable import Navinx

struct CarScreenRulesTests {
    private func row(_ id: String, _ action: CarAction = .play(.queue(index: 0)), playing: Bool = false) -> CarRow {
        CarRow(id: id, title: id, action: action, isCurrentSong: playing)
    }

    @Test func tabsAreCutToTheCarsMaximum() {
        let tabs = ["home", "new", "playlists", "library", "extra"].map {
            CarTab(id: $0, title: $0, symbol: "music.note", destination: .home)
        }
        #expect(CarScreenRules.tabs(tabs, maximum: 4).map(\.id) == ["home", "new", "playlists", "library"])
        #expect(CarScreenRules.tabs(tabs, maximum: 10).count == 5)
        #expect(CarScreenRules.tabs(tabs, maximum: 0).isEmpty)
        #expect(CarScreenRules.tabs(tabs, maximum: -1).isEmpty)
    }

    @Test func pagesAreCutToTheCarsRowsAndSections() {
        let page = CarPage(title: "Home", sections: [
            CarSection(title: "A", rows: [row("a1"), row("a2"), row("a3")]),
            CarSection(title: "B", rows: [row("b1"), row("b2")]),
            CarSection(title: "C", rows: [row("c1")]),
        ])
        let cut = CarScreenRules.cut(page, to: CarLimits(items: 4, sections: 2, screensLeft: 3))
        #expect(cut.sections.map(\.title) == ["A", "B"])
        #expect(cut.sections.map { $0.rows.map(\.id) } == [["a1", "a2", "a3"], ["b1"]])

        let fewer = CarScreenRules.cut(page, to: CarLimits(items: 3, sections: 12, screensLeft: 3))
        #expect(fewer.sections.map(\.title) == ["A"], "a section left with no row is dropped")
    }

    @Test func theEmptyLineShowsOnlyWithNoRow() {
        let empty = CarPage(title: "Downloaded Songs", sections: [CarSection(rows: [])], emptyText: "No downloaded songs")
        #expect(CarScreenRules.emptyLine(of: empty) == "No downloaded songs")
        var full = empty
        full.sections = [CarSection(rows: [row("s1")])]
        #expect(CarScreenRules.emptyLine(of: full) == nil)
    }

    @Test func screensLeftCountDownToTheDeepestStack() {
        let root = CarScreenRules.limits(items: 12, sections: 4, stackCount: 1)
        #expect(root == CarLimits(items: 12, sections: 4, screensLeft: 4))

        var limits = root
        var stack = 1
        var pushed = 0
        while let next = CarScreenRules.limitsForPush(from: limits, stackCount: stack) {
            limits = next
            stack += 1
            pushed += 1
        }
        #expect(pushed == 4, "the root and four more: Apple's five")
        #expect(limits.screensLeft == 0)
        #expect(stack == CarScreenRules.deepestStack)
    }

    @Test func aPushNeverPassesTheStackItself() {
        // The page says three more, but the stack (Now Playing and Up Next on it) has room for one.
        let parent = CarLimits(items: 12, sections: 4, screensLeft: 3)
        #expect(CarScreenRules.limitsForPush(from: parent, stackCount: 3)?.screensLeft == 1)
        #expect(CarScreenRules.limitsForPush(from: parent, stackCount: 5) == nil)
        #expect(CarScreenRules.limitsForPush(from: CarLimits(items: 12, sections: 4, screensLeft: 0), stackCount: 1) == nil)
    }

    /// N109: a new song asks for Up Next alone, a heart for Liked Songs too; the rest keep their rows.
    @Test func aNewSongAsksForNoPageButUpNext() {
        let pages: [CarDestination] = [.home, .new, .playlists, .library, .favorites, .downloads, .album(id: "a"), .artist(id: "r"), .playlist(id: "p"), .queue]
        #expect(pages.filter { CarScreenRules.refills($0, on: .song, songMoved: true) } == [.queue])
        #expect(pages.filter { CarScreenRules.refills($0, on: .song, songMoved: false) } == [.favorites, .queue])
        #expect(pages.filter { CarScreenRules.refills($0, on: .queue, songMoved: false) } == [.queue])
        #expect(pages.allSatisfy { CarScreenRules.refills($0, on: .library, songMoved: false) })
        #expect(pages.allSatisfy { CarScreenRules.refills($0, on: .state, songMoved: false) })
    }

    /// A page that failed or came back empty tries again at the next song; one with rows, or on its way, doesn't.
    @Test func aPageWithNoRowTriesAgainAtTheNextSong() {
        func refills(_ page: CarPage?) -> Bool { CarScreenRules.refills(.album(id: "a"), on: .song, songMoved: true, shown: page) }
        #expect(refills(CarPage(title: "", sections: [], emptyText: "Error loading album", isFailure: true)))
        #expect(refills(CarPage(title: "Albums", sections: [], emptyText: "No albums")))
        #expect(refills(CarPage(title: "Albums", sections: [CarSection(rows: [])])))
        #expect(!refills(CarPage(title: "Album", sections: [CarSection(rows: [row("s1")])])))
        #expect(!refills(nil))
    }

    @Test func thePlayingMarkFollowsTheSong() {
        var one = row("one", playing: true)
        one.songID = "s1"
        #expect(!CarScreenRules.isPlaying(one, currentSongID: "s2"))
        #expect(CarScreenRules.isPlaying(one, currentSongID: "s1"))
        #expect(!CarScreenRules.isPlaying(one, currentSongID: nil))
        // A row that isn't a song's keeps what the content gave it.
        #expect(CarScreenRules.isPlaying(row("queue", playing: true), currentSongID: "s2"))
    }

    @Test func aFailureNeverTakesThePlaceOfRows() {
        let shown = CarPage(title: "Album", sections: [CarSection(rows: [row("s1")])])
        let failed = CarPage(title: "", sections: [], emptyText: "Error loading album", isFailure: true)
        let emptied = CarPage(title: "Album", sections: [], emptyText: "Album not found")
        #expect(!CarScreenRules.replaces(shown, with: failed))
        #expect(CarScreenRules.replaces(shown, with: emptied))
        #expect(CarScreenRules.replaces(nil, with: failed))
        #expect(CarScreenRules.replaces(failed, with: failed))
        #expect(CarScreenRules.replaces(failed, with: shown))
    }

    @Test func rowsThatOpenGetTheDisclosureAndTheCurrentSongThePlayingMark() {
        let opens = row("album", .open(.album(id: "a1")))
        let plays = row("song", .play(.songs(of: .album(id: "a1"), startAt: 2)), playing: true)

        #expect(CarScreenRules.marks(for: opens, screensLeft: 2)
            == .init(disclosure: true, playing: false, enabled: true))
        #expect(CarScreenRules.marks(for: plays, screensLeft: 2)
            == .init(disclosure: false, playing: true, enabled: true))
        // No screen left: a row that would open can't (the content should have made it play).
        #expect(CarScreenRules.marks(for: opens, screensLeft: 0)
            == .init(disclosure: false, playing: false, enabled: false))
        #expect(CarScreenRules.marks(for: plays, screensLeft: 0).enabled)
    }

    @Test func eachStateShowsItsLine() {
        #expect(CarScreenRules.root(for: .ready(isOnline: true)) == .tabs)
        #expect(CarScreenRules.root(for: .ready(isOnline: false)) == .tabs)
        #expect(CarScreenRules.root(for: .connecting) == .line("Connecting…", spinner: true))
        #expect(CarScreenRules.root(for: .signedOut) == .line("Open Navinx to sign in", spinner: false))
        #expect(CarScreenRules.root(for: .locked) == .line("Unlock your iPhone first.", spinner: false))
        #expect(CarScreenRules.root(for: .unreachable) == .line("Navinx can't reach your server.", spinner: false))
    }
}
