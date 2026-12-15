import Testing
import SubsonicKit
@testable import PlaybackKit

private func ids(_ queue: PlayQueue) -> [String] { queue.songs.map(\.id) }
private func queued(_ queue: PlayQueue) -> [String] { queue.songs[queue.queuedRange].map(\.id) }

/// N88 (D364): the user's queue, Spotify's: current → the queue → the rest of the source.
@Suite struct UserQueueTests {
    private func playing(_ list: [Song], at start: Int = 0) -> PlayQueue {
        var queue = PlayQueue()
        queue.load(list, startIndex: start)
        return queue
    }

    @Test func addToQueueGoesNextInTheOrderAdded() {
        var queue = playing(songs("a", "b", "c"))
        queue.enqueue([song("x")])
        queue.enqueue(songs("y", "z"))
        #expect(ids(queue) == ["a", "x", "y", "z", "b", "c"])
        #expect(queued(queue) == ["x", "y", "z"])
    }

    @Test func playNextGoesToTheTopKeepingItsOwnOrder() {
        var queue = playing(songs("a", "b"))
        queue.enqueue(songs("x", "y"))
        queue.insertNext(songs("p", "q"))
        #expect(ids(queue) == ["a", "p", "q", "x", "y", "b"])
        #expect(queued(queue) == ["p", "q", "x", "y"])
    }

    @Test func anEmptyQueueLetsTheSourceCarryOn() {
        var queue = playing(songs("a", "b", "c"))
        queue.enqueue([song("x")])
        queue.move(to: queue.indexForNext(repeat: .off)!)
        #expect(queue.current?.id == "x")
        #expect(queue.queuedRange.isEmpty)
        queue.move(to: queue.indexForNext(repeat: .off)!)
        #expect(queue.current?.id == "b")
    }

    /// The owner's change (2026-12-14): a queued song that played stays in the history where it played.
    @Test func previousWalksBackThroughPlayedQueuedSongsAndForwardAgain() {
        var queue = playing(songs("a", "b", "c"))
        queue.enqueue(songs("x", "y"))
        for _ in 0..<3 { queue.move(to: queue.indexForNext(repeat: .off)!) }
        #expect(queue.current?.id == "b")
        queue.enqueue([song("z")])
        queue.move(to: queue.indexForPrevious(repeat: .off)!)
        #expect(queue.current?.id == "y")
        queue.move(to: queue.indexForPrevious(repeat: .off)!)
        #expect(queue.current?.id == "x")
        // Not back in "Next in Queue": only z waits there.
        #expect(queued(queue) == ["z"])
        var walked: [String] = []
        while let next = queue.indexForNext(repeat: .off) {
            queue.move(to: next)
            walked.append(queue.current!.id)
        }
        #expect(walked == ["y", "b", "z", "c"])
    }

    @Test func repeatAllLoopsOnlyTheSource() {
        var queue = playing(songs("a", "b"))
        queue.enqueue([song("x")])
        for _ in 0..<2 { queue.move(to: queue.indexForNext(repeat: .all)!) }
        #expect(queue.current?.id == "b")
        let wrap = queue.indexForNext(repeat: .all)!
        #expect(wrap == 0)
        queue.move(to: wrap, startingOver: true)
        #expect(ids(queue) == ["a", "b"])
        #expect(queue.current?.id == "a")
    }

    @Test func repeatOneRepeatsTheCurrentSong() {
        var queue = playing(songs("a", "b"))
        queue.enqueue([song("x")])
        #expect(queue.indexAfterEnd(repeat: .one) == queue.currentIndex)
    }

    @Test func shuffleReordersOnlyTheSource() {
        var queue = playing(songs("a", "b", "c", "d", "e", "f", "g", "h"))
        queue.enqueue(songs("x", "y"))
        queue.setShuffle(true)
        #expect(queue.current?.id == "a")
        #expect(queued(queue) == ["x", "y"])
        #expect(Array(ids(queue).prefix(3)) == ["a", "x", "y"])
        queue.setShuffle(false)
        #expect(ids(queue) == ["a", "x", "y", "b", "c", "d", "e", "f", "g", "h"])
    }

    /// The owner's change (2026-12-14): shuffle mixes only what's still to come; played queued songs stay in
    /// the history, and Previous reaches them.
    @Test func shuffleLeavesTheHistoryAndItsQueuedSongs() {
        var queue = playing(songs("a", "b", "c", "d", "e", "f"))
        queue.enqueue([song("x")])
        for _ in 0..<3 { queue.move(to: queue.indexForNext(repeat: .off)!) }
        #expect(ids(queue).prefix(4) == ["a", "x", "b", "c"])
        queue.enqueue([song("y")])
        queue.setShuffle(true)
        #expect(Array(ids(queue).prefix(5)) == ["a", "x", "b", "c", "y"])
        #expect(Set(ids(queue).suffix(3)) == ["d", "e", "f"])
        queue.move(to: queue.indexForPrevious(repeat: .off)!)
        queue.move(to: queue.indexForPrevious(repeat: .off)!)
        #expect(queue.current?.id == "x")
    }

    @Test func aNewSourceKeepsTheQueue() {
        var queue = playing(songs("a", "b"))
        queue.enqueue([song("x")])
        queue.load(songs("c", "d"), keepingQueue: true)
        #expect(ids(queue) == ["c", "x", "d"])
        #expect(queued(queue) == ["x"])
        queue.load(songs("e"))
        #expect(ids(queue) == ["e"])
    }

    @Test func aSongTappedPastTheQueueKeepsItNext() {
        var queue = playing(songs("a", "b", "c"))
        queue.enqueue([song("x")])
        queue.move(to: 3)
        #expect(queue.current?.id == "c")
        #expect(ids(queue) == ["a", "b", "c", "x"])
        #expect(queued(queue) == ["x"])
    }

    @Test func aQueuedSongTappedPassesOverThoseBeforeIt() {
        var queue = playing(songs("a", "b"))
        queue.enqueue(songs("x", "y", "z"))
        queue.move(to: 2)
        #expect(queue.current?.id == "y")
        #expect(queued(queue) == ["z"])
    }

    @Test func clearTakesOutOnlyTheWaitingSongs() {
        var queue = playing(songs("a", "b"))
        queue.enqueue(songs("x", "y"))
        queue.move(to: 1)
        #expect(queue.removeQueued() == 1)
        #expect(ids(queue) == ["a", "x", "b"])
        #expect(queue.current?.id == "x")
    }

    @Test func theSavedQueueKeepsBothParts() {
        var queue = playing(songs("a", "b"))
        queue.enqueue(songs("x", "y"))
        queue.move(to: 1)
        let restored = PlayQueue(saved: queue.saved, isShuffled: false)
        #expect(ids(restored) == ["a", "x", "y", "b"])
        #expect(restored.current?.id == "x")
        #expect(queued(restored) == ["y"])
        #expect(restored.wasQueued(at: 1))
    }
}
