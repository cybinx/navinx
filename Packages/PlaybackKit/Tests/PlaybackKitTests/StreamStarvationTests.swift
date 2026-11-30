import Foundation
import Testing
@testable import PlaybackKit

/// C105 (D284): a stream whose data ran out with no failure, and when the next song is fetched.
@Suite struct StreamStarvationTests {
    /// Ticks every quarter second, the clock moving `share` of real time from `from`.
    private func run(
        _ watch: inout StreamStarvation, seconds: TimeInterval, share: Double, from start: TimeInterval = 10,
        wallFrom: TimeInterval = 0, duration: TimeInterval? = 200
    ) -> StreamStarvation.Verdict? {
        var verdict: StreamStarvation.Verdict?
        var step = 0.0
        while step <= seconds {
            let result = watch.tick(wall: wallFrom + step, position: start + step * share, rate: 1, duration: duration)
            if result != .fine, verdict == nil { verdict = result }
            step += 0.25
        }
        return verdict
    }

    @Test func aClockAtSpeedIsFine() {
        var watch = StreamStarvation()
        #expect(run(&watch, seconds: 20, share: 1) == nil)
    }

    @Test func aCreepingClockIsStarvedWhereItBeganToCreep() {
        var watch = StreamStarvation()
        #expect(run(&watch, seconds: 5, share: 1) == nil)
        // The simulator's starved stream: the clock at 0.4× from 15 s in.
        let verdict = run(&watch, seconds: 5, share: 0.4, from: 15, wallFrom: 5.25)
        #expect(verdict == .starved(position: 15))
    }

    @Test func aShortSlowPatchIsFine() {
        var watch = StreamStarvation()
        #expect(run(&watch, seconds: 1.5, share: 0.4) == nil)
        #expect(run(&watch, seconds: 10, share: 1, from: 10.6, wallFrom: 1.75) == nil)
    }

    @Test func nearTheEndOrWithNoLengthItIsLeftAlone() {
        var near = StreamStarvation()
        #expect(run(&near, seconds: 5, share: 0.4, from: 198.5) == nil)
        var unknown = StreamStarvation()
        #expect(run(&unknown, seconds: 5, share: 0.4, duration: nil) == nil)
    }

    @Test func aStoppedClockIsTheNetworksWaitNotAStarvedStream() {
        // A real stall stops the clock and the ticks with it: the next tick comes late.
        var watch = StreamStarvation()
        #expect(watch.tick(wall: 0, position: 10, rate: 1, duration: 200) == .fine)
        #expect(watch.tick(wall: 6, position: 10.1, rate: 1, duration: 200) == .fine)
        #expect(watch.tick(wall: 6.25, position: 10.35, rate: 1, duration: 200) == .fine)
    }

    @Test func atHalfSpeedTheClockIsMeasuredAgainstHalfSpeed() {
        var watch = StreamStarvation()
        var step = 0.0
        var verdict = StreamStarvation.Verdict.fine
        while step <= 10 {
            verdict = watch.tick(wall: step, position: 10 + step * 0.5, rate: 0.5, duration: 200)
            if verdict != .fine { break }
            step += 0.25
        }
        #expect(verdict == .fine)
    }

    @Test func theNextSongWaitsForTheCurrentOneToBeFetched() {
        #expect(NextLineUp.isDue(currentIsFile: true, isFetched: false, position: 0, duration: 200))
        #expect(NextLineUp.isDue(currentIsFile: false, isFetched: true, position: 0, duration: 200))
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 10, duration: 200))
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: nil, duration: nil))
        // Close to the end it's lined up anyway, so the change stays gapless.
        #expect(NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 171, duration: 200))
    }
}
