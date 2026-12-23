import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// N103 (D388): what the system does to the own engine's output at an interruption (Siri, a call, a navigation
/// prompt, another app's audio) or a route change, and how the song carries on. The owner (2026-12-19): after an
/// interruption the song stayed stuck, silent, until another song was loaded.
@MainActor
@Suite(.serialized) struct InterruptedOutputTests {
    private final class Log {
        var events: [AudioEngineEvent] = []
        var failures: Int { events.filter { if case .failed = $0 { true } else { false } }.count }
        func contains(_ event: AudioEngineEvent) -> Bool { events.contains(event) }
    }

    private func makeEngine(_ usesReceiver: Bool = true) -> (SampleEngine, Log) {
        let engine = SampleEngine(usesReceiver: usesReceiver)
        engine.volume = 0
        let log = Log()
        engine.onEvent = { log.events.append($0) }
        return (engine, log)
    }

    /// The stuck song: through iOS 27's receiver a flush the engine didn't make cancels the send waiting for room,
    /// and nothing else is said. Before N103 the feed took that for its own flush and ended; the clock ran out of
    /// samples and held, "playing", until another song was loaded.
    @Test(arguments: [true, false])
    func aFlushTheEngineDidNotMakeRefillsAndTheSongPlaysOn(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try TestAudio.tone(seconds: 6), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        let before = try #require(engine.currentTime)
        engine.flushAsTheSystemWouldForTests()
        #expect(await eventually(.seconds(3)) { engine.systemFlushCount >= 1 && engine.refillCount >= 1 })
        // From where it stood, not the top, and playing on.
        #expect(await eventually(.seconds(3)) { engine.isSoundingNow && (engine.currentTime ?? 0) > before })
        #expect(await eventually(.seconds(15)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }

    /// The same while paused by an interruption: Play goes on from where it stood.
    @Test(arguments: [true, false])
    func aFlushWhilePausedLeavesASongThatPlays(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try TestAudio.tone(seconds: 2), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.pause()
        let held = try #require(engine.currentTime)
        try await Task.sleep(for: .milliseconds(300))
        engine.flushAsTheSystemWouldForTests()
        try await Task.sleep(for: .milliseconds(500))
        #expect(abs((engine.currentTime ?? 0) - held) < 0.05)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }

    /// Apple's header: at an interruption the system sets the synchronizer's rate to 0 by itself. Before N103 the
    /// engine never noticed (the system's player did), so the song sat "playing" with its clock stopped. Now it's
    /// told as a stop of the system's, as today's engine tells it, and Play goes on.
    @Test(arguments: [true, false])
    func aClockTheSystemStoppedIsToldAsAStopAndPlayGoesOn(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try TestAudio.tone(seconds: 2), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.stopClockAsTheSystemWouldForTests()
        #expect(await eventually(.seconds(3)) { log.contains(.playing(false)) })
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }

    /// Whatever ends the feed with nothing said, the song doesn't sit silent: it goes in again from where it is.
    @Test func aFeedThatEndedWithNothingSaidStartsAgain() async throws {
        let (engine, log) = makeEngine()
        engine.load(try TestAudio.tone(seconds: 3), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.endFeedForTests()
        #expect(await eventually(.seconds(15)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }

    /// Play while the feed has ended (held, "playing"): the song goes in again at once, no skip needed.
    @Test func playRecoversAFeedThatEnded() async throws {
        let (engine, log) = makeEngine()
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.endFeedForTests()
        try await Task.sleep(for: .milliseconds(300))
        let refills = engine.refillCount
        engine.play()
        #expect(engine.refillCount == refills + 1)
        let place = try #require(engine.currentTime)
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow && (engine.currentTime ?? 0) > place + 0.3 })
        #expect(log.failures == 0)
        engine.stop()
    }

    /// An interruption while paused (or a route change): the next Play puts the song in again from the place; a
    /// pause and Play with nothing in between only starts the clock, as before.
    @Test(arguments: [true, false])
    func playAfterAnInterruptionRefillsFromThePlace(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.5 })
        engine.pause()
        engine.play()
        #expect(engine.refillCount == 0)
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 1 })
        engine.pause()
        let held = try #require(engine.currentTime)
        engine.outputDisturbed("a test")
        try await Task.sleep(for: .milliseconds(300))
        engine.play()
        #expect(engine.refillCount == 1)
        #expect(abs((engine.currentTime ?? 0) - held) < 0.05)
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow && (engine.currentTime ?? 0) > held + 0.3 })
        #expect(log.failures == 0)
        engine.stop()
    }

    /// A renderer whose clock stands still under a running rate (nothing rendered: the session taken away under
    /// it) is replaced at the same place, as N90 replaces a failed one.
    @Test func aClockStandingStillGetsANewOutputAtTheSamePlace() async throws {
        let (engine, log) = makeEngine()
        var sessions = 0
        engine.onNewOutput = { sessions += 1 }
        engine.load(try TestAudio.tone(seconds: 3), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.freezeClockForTests()
        #expect(await eventually(.seconds(20)) { log.contains(.ended) })
        #expect(engine.outputRenewals == 1)
        #expect(sessions == 1)
        #expect(log.failures == 0)
    }
}

/// N103: the watch's verdicts, tick by tick (`OutputWatch`).
@Suite struct OutputWatchTests {
    private func glance(
        _ wall: TimeInterval, clock: TimeInterval, rate: Float = 1, plays: Bool = true, isHeld: Bool = false,
        meant: Bool = true, feeding: Bool = true, finished: Bool = false
    ) -> OutputWatch.Glance {
        OutputWatch.Glance(
            wall: wall, clock: clock, rate: rate, plays: plays, isHeld: isHeld, isMeantToRun: meant, isFeeding: feeding,
            isFinished: finished
        )
    }

    @Test func aRunningClockIsFine() {
        var watch = OutputWatch()
        for tick in 0..<200 {
            let wall = Double(tick) * 0.05
            #expect(watch.look(glance(wall, clock: wall)) == .fine)
        }
    }

    @Test func aRateTheSystemSetToZeroIsAStopAfterAMoment() {
        var watch = OutputWatch()
        #expect(watch.look(glance(0, clock: 0)) == .fine)
        #expect(watch.look(glance(0.05, clock: 0.05, rate: 0)) == .fine)
        #expect(watch.look(glance(0.2, clock: 0.05, rate: 0)) == .fine)
        #expect(watch.look(glance(0.4, clock: 0.05, rate: 0)) == .stoppedBySystem)
        // The engine's own stops never count: its hold for samples, the clock not started yet, a pause.
        var held = OutputWatch()
        var notStarted = OutputWatch()
        var paused = OutputWatch()
        for tick in 0..<40 {
            let wall = Double(tick) * 0.05
            #expect(held.look(glance(wall, clock: 1, rate: 0, isHeld: true)) == .fine)
            #expect(notStarted.look(glance(wall, clock: 0, rate: 0, meant: false)) == .fine)
            #expect(paused.look(glance(wall, clock: 1, rate: 0, plays: false)) == .fine)
        }
        // A moment at 0 that ends (the clock started again) is forgotten.
        var brief = OutputWatch()
        #expect(brief.look(glance(0, clock: 0, rate: 0)) == .fine)
        #expect(brief.look(glance(0.2, clock: 0, rate: 1)) == .fine)
        #expect(brief.look(glance(0.4, clock: 0.2, rate: 0)) == .fine)
        #expect(brief.look(glance(0.6, clock: 0.2, rate: 0)) == .fine)
    }

    @Test func aClockStandingStillUnderARunningRateIsFoundAfterFiveSeconds() {
        var watch = OutputWatch()
        var verdicts: [OutputWatch.Verdict] = []
        for tick in 0...120 {
            verdicts.append(watch.look(glance(Double(tick) * 0.05, clock: 2)))
        }
        let found = verdicts.firstIndex(of: .clockStandsStill)
        #expect(found.map { abs(Double($0) * 0.05 - (OutputWatch.stillAfter + 0.05)) < 0.06 } == true)
        // Moving now and then (AirPlay 2 filling its buffer, then running) is fine.
        var slow = OutputWatch()
        for tick in 0...200 {
            let wall = Double(tick) * 0.05
            #expect(slow.look(glance(wall, clock: wall < 3 ? 0 : wall - 3)) == .fine)
        }
    }

    @Test func aFeedThatEndedWithTheSongUnfinishedIsFoundAfterTwoSeconds() {
        var watch = OutputWatch()
        #expect(watch.look(glance(0, clock: 0, feeding: false)) == .fine)
        #expect(watch.look(glance(1.9, clock: 1.9, isHeld: true, feeding: false)) == .fine)
        #expect(watch.look(glance(2.0, clock: 1.9, isHeld: true, feeding: false)) == .feedEnded)
        // A run handing over to the next for a moment, or the song's end in, is fine.
        var handOver = OutputWatch()
        #expect(handOver.look(glance(0, clock: 0, feeding: false)) == .fine)
        #expect(handOver.look(glance(1, clock: 1, feeding: true)) == .fine)
        #expect(handOver.look(glance(2.5, clock: 2.5, feeding: false)) == .fine)
        var finished = OutputWatch()
        for tick in 0..<100 {
            let wall = Double(tick) * 0.05
            #expect(finished.look(glance(wall, clock: wall, feeding: false, finished: true)) == .fine)
        }
    }
}
