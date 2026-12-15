import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// Navinx's own engine (N87) on FLAC tones written to disk, through both sets of renderer calls: what
/// `QueuePlayerEngineTests` asks of today's engine, where it applies, and the own engine's own.
@MainActor
@Suite(.serialized) struct SampleEngineTests {
    private final class Log {
        var events: [AudioEngineEvent] = []
        var positions: [TimeInterval] {
            events.compactMap { if case .position(let seconds) = $0 { seconds } else { nil } }
        }
        var durations: [TimeInterval] {
            events.compactMap { if case .duration(let seconds) = $0 { seconds } else { nil } }
        }
        func contains(_ event: AudioEngineEvent) -> Bool { events.contains(event) }
        func count(_ event: AudioEngineEvent) -> Int { events.filter { $0 == event }.count }
    }

    private func makeEngine(_ usesReceiver: Bool) -> (SampleEngine, Log) {
        let engine = SampleEngine(usesReceiver: usesReceiver)
        engine.volume = 0
        let log = Log()
        engine.onEvent = { log.events.append($0) }
        return (engine, log)
    }

    private func tone(_ seconds: Double, pitch: Float = 440) throws -> URL {
        try TestAudio.tone(seconds: seconds, pitch: pitch)
    }

    @Test(arguments: [true, false])
    func itPlaysToTheEndAndSaysSo(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        if #available(iOS 27.0, macOS 27.0, *) { #expect(engine.isUsingReceiver == usesReceiver) }
        engine.load(try tone(0.5), start: 0, next: nil)
        engine.play()
        #expect(engine.hasItem)
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.contains(.playing(true)))
        #expect(log.contains(.buffering(false)))
        #expect(log.contains(.playing(false)))
        #expect(!engine.hasItem)
    }

    @Test func aSongLoadedOverAnotherSaysItIsNotBuffering() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(3), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        log.events = []
        engine.load(try tone(3), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.buffering(false)) })
        engine.stop()
    }

    @Test func itReportsTheExactDurationAndStaysPausedUntilPlayed() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(1.25), start: 0, next: nil)
        #expect(await eventually(.seconds(5)) { log.durations == [1.25] })
        try await Task.sleep(for: .milliseconds(400))
        #expect(!engine.isSoundingNow)
        #expect(!log.contains(.playing(true)))
        #expect(engine.currentTime == 0)
        engine.stop()
    }

    @Test(arguments: [true, false])
    func itMovesToTheQueuedSongWithoutEndingOrStopping(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try tone(0.5), start: 0, next: try tone(3))
        engine.play()
        let clock = ContinuousClock()
        let started = clock.now
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(!log.contains(.ended))
        #expect(engine.hasItem)
        #expect(log.count(.playing(false)) == 0)
        #expect(log.durations.last == 3)
        // The join costs no time: the second song is under way when the first one's half second is over.
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        let elapsed = (clock.now - started) / .seconds(1)
        let place = engine.currentTime ?? 0
        #expect(abs(elapsed - 0.5 - place) < 0.6)
        engine.stop()
    }

    @Test func itCanMoveAgainAfterLiningUpAnotherSong() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(0.4), start: 0, next: try tone(2))
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        engine.setNext(try tone(0.4))
        #expect(await eventually(.seconds(10)) { log.count(.advanced) == 2 })
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.count(.advanced) == 2)
    }

    @Test func advancingReportsBeforeReturning() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(5), start: 0, next: try tone(5, pitch: 660))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        engine.advanceToNext()
        #expect(log.count(.advanced) == 1)
        // It goes on playing, from the next song's top.
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow && (engine.currentTime ?? 9) < 2 })
        engine.stop()
    }

    @Test func advancingWithNothingQueuedDoesNothing() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(5), start: 0, next: nil)
        engine.advanceToNext()
        #expect(!log.contains(.advanced))
        #expect(engine.hasItem)
        engine.stop()
    }

    @Test func removingTheQueuedSongEndsWithoutIt() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(0.6), start: 0, next: try tone(3))
        engine.setNext(nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(!log.contains(.advanced))
    }

    /// The next song's samples are already in (both songs are short and the renderer takes them at once):
    /// changing it takes them back from the join on, on both sets of calls, paused or playing.
    @Test(arguments: [true, false])
    func aNextSongChangedAfterItsSamplesWentInIsTakenBack(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try tone(0.5), start: 0, next: try tone(0.3))
        // Paused: wait for the join to have been made.
        try await Task.sleep(for: .milliseconds(600))
        engine.setNext(try tone(1.5))
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(await eventually(.seconds(5)) { log.durations.last == 1.5 })
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.count(.advanced) == 1)
        #expect(log.durations.first == 0.5 && log.durations.last == 1.5)
        // iOS 27's receiver takes the samples back cleanly. With iOS 26's calls the renderer reports a flush of
        // its own some time after `flush(fromSourceTime:)` (seen on the simulator): the engine enqueues again
        // from the playhead, once.
        #expect(engine.systemFlushCount <= (usesReceiver ? 0 : 1))
    }

    /// The live check's catch: a seek emptied the timeline and the song lined up next with it.
    @Test func theQueuedSongStaysLinedUpThroughASeek() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(6), start: 0, next: try tone(2))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        engine.seek(to: 5.5)
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(!log.contains(.ended))
        #expect(log.durations.last == 2)
        engine.stop()
    }

    @Test(arguments: [true, false])
    func aSeekLandsWhereAskedAndTheSongEndsOnTime(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.load(try tone(20), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        log.events = []
        engine.seek(to: 18.5)
        #expect(engine.currentTime == 18.5)
        let clock = ContinuousClock()
        #expect(await eventually(.seconds(5)) { log.positions.first == 18.5 })
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        let started = clock.now
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        let took = (clock.now - started) / .seconds(1)
        #expect(abs(took - 1.5) < 0.4)
        #expect((log.positions.max() ?? 0) <= 20)
        #expect(log.positions.allSatisfy { $0 >= 18.5 })
    }

    @Test func aStartInsideTheSongAndAPausedSeekStayPaused() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(10), start: 4, next: nil)
        #expect(await eventually(.seconds(5)) { log.positions.last == 4 })
        engine.seek(to: 7)
        #expect(await eventually(.seconds(5)) { log.positions.last == 7 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(!engine.isSoundingNow)
        #expect(engine.currentTime == 7)
        #expect(!log.contains(.playing(true)))
        engine.stop()
    }

    @Test func pauseHoldsTheClockAndPlayGoesOn() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.pause()
        #expect(log.events.last == .buffering(false) || log.events.last == .playing(false))
        let held = try #require(engine.currentTime)
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.currentTime == held)
        engine.play(fadeIn: 0.1)
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > held + 0.2 })
        engine.pause(fadeOut: 0.1)
        #expect(log.events.last == .playing(false) || log.events.last == .buffering(false))
        #expect(await eventually(.seconds(2)) { !engine.isSoundingNow })
        engine.stop()
    }

    @Test func aFileThatIsNotFLACIsGivenBack() async throws {
        let (engine, log) = makeEngine(true)
        var given: [(SongSource, TimeInterval?)] = []
        engine.onUnplayable = { given.append(($0, $1)) }
        let other = try TestAudio.tone(seconds: 1, flac: false)
        engine.load(other, start: 2, next: nil)
        #expect(await eventually(.seconds(5)) { given.count == 1 })
        #expect(given.first?.0.url == other)
        #expect(given.first?.1 == 2)
        #expect(!log.events.contains { if case .failed = $0 { true } else { false } })
        // And as the song lined up next: given back with no start, the current song ending as if alone.
        given = []
        engine.load(try tone(0.5), start: 0, next: other)
        engine.play()
        #expect(await eventually(.seconds(5)) { given.count == 1 && given[0].1 == nil })
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(!log.contains(.advanced))
    }

    @Test func aMissingFileFails() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(URL(filePath: "/nowhere/song.flac"), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { log.events.contains { if case .failed(_, false) = $0 { true } else { false } } })
        #expect(engine.hasItem)
        engine.stop()
    }

    @Test func aMediaServicesResetLeavesAnEngineThatPlays() async throws {
        let (engine, log) = makeEngine(true)
        engine.load(try tone(5), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        engine.resetMediaServices()
        #expect(!engine.hasItem)
        #expect(engine.volume == 0)
        log.events = []
        engine.load(try tone(0.5), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
    }
}

/// `EngineRouter` (N87) on two fake engines: which engine a song goes to, and the hand-overs between them.
@MainActor
@Suite struct EngineRouterTests {
    private let flac = SongSource(url: URL(string: "https://music.example/rest/stream?id=flac")!, timing: .progressiveFromStart)
    private let flac2 = SongSource(url: URL(string: "https://music.example/rest/stream?id=flac2")!, timing: .progressiveFromStart)
    private let mp3 = SongSource(url: URL(string: "https://music.example/rest/stream?id=mp3")!, timing: .progressive)

    private func makeRouter() -> (EngineRouter, classic: FakeEngine, own: FakeEngine, events: () -> [AudioEngineEvent]) {
        let classic = FakeEngine()
        let own = FakeEngine()
        let router = EngineRouter(classic: classic, own: own) { $0.timing == .progressiveFromStart }
        let box = EventBox()
        router.onEvent = { box.events.append($0) }
        return (router, classic, own, { box.events })
    }

    private final class EventBox {
        var events: [AudioEngineEvent] = []
    }

    @Test func aSongGoesToTheEngineThatPlaysItWithItsNextWhenBothAreForIt() {
        let (router, classic, own, _) = makeRouter()
        router.load(flac, start: 3, next: flac2)
        #expect(router.isOnOwnEngine)
        #expect(own.loadedSources == [flac] && own.loadStarts == [3] && own.nextSource == flac2)
        #expect(classic.loadedSources.isEmpty)
        router.load(mp3, start: 0, next: nil)
        #expect(!router.isOnOwnEngine)
        #expect(own.stops == 1)
        #expect(classic.loadedSources == [mp3])
    }

    @Test func aNextSongForTheOtherEngineIsHandedOverAtTheEnd() async {
        let (router, classic, own, events) = makeRouter()
        router.load(flac, start: 0, next: mp3)
        router.play()
        #expect(own.nextSource == nil)
        own.send(.duration(100))
        own.send(.position(50))
        #expect(classic.loadedSources.isEmpty)
        // Ten seconds before the end the other engine loads it, paused; nobody hears of that.
        own.send(.position(91))
        #expect(classic.loadedSources == [mp3] && !classic.isPlaying)
        classic.send(.duration(200))
        #expect(!events().contains(.duration(200)))
        // The end: as the real engines say it, not playing first.
        own.send(.playing(false))
        own.send(.buffering(false))
        own.send(.ended)
        #expect(classic.isPlaying)
        #expect(!router.isOnOwnEngine)
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!events().contains(.ended) && !events().contains(.playing(false)))
        #expect(Array(events().suffix(2)) == [.advanced, .duration(200)])
        // The player lines up the song after it, on the engine now playing.
        router.setNext(flac)
        #expect(classic.nextSource == nil)
        router.setNext(mp3)
        #expect(classic.nextSource == mp3)
    }

    @Test func aStopByTheSystemIsStillTold() async {
        let (router, _, own, events) = makeRouter()
        router.load(flac, start: 0, next: mp3)
        router.play()
        own.send(.playing(false))
        own.send(.buffering(false))
        #expect(await eventually { events().contains(.playing(false)) && events().contains(.buffering(false)) })
    }

    @Test func nextPressedHandsOverAtOnce() {
        let (router, classic, own, events) = makeRouter()
        router.load(mp3, start: 0, next: flac)
        router.play()
        #expect(classic.nextSource == nil)
        router.advanceToNext()
        #expect(router.isOnOwnEngine)
        #expect(own.loadedSources == [flac] && own.isPlaying)
        #expect(events().contains(.advanced))
        #expect(classic.stops == 1)
    }

    @Test func anotherSpeedMovesTheSongToTodaysEngine() {
        let (router, classic, own, _) = makeRouter()
        router.load(flac, start: 0, next: flac2)
        router.play()
        own.clock = 42
        router.setRate(1.5, preservesPitch: true)
        #expect(!router.isOnOwnEngine)
        #expect(classic.loadedSources == [flac] && classic.loadStarts == [42] && classic.isPlaying)
        #expect(classic.nextSource == flac2)
        #expect(classic.rate == 1.5)
        // And the next loads stay there while the speed does.
        router.load(flac2, start: 0, next: nil)
        #expect(!router.isOnOwnEngine)
    }

    /// M21 (D369): the Mac's AirPlay picker opened: today's engine for this song and every later one.
    @Test func keepingToTodaysEngineMovesTheSongAndKeepsTheRest() {
        let (router, classic, own, _) = makeRouter()
        router.load(flac, start: 0, next: flac2)
        router.play()
        own.clock = 17
        router.keepToClassic()
        #expect(!router.isOnOwnEngine)
        #expect(classic.loadedSources == [flac] && classic.loadStarts == [17] && classic.isPlaying)
        #expect(classic.nextSource == flac2)
        router.load(flac2, start: 0, next: nil)
        #expect(!router.isOnOwnEngine)
    }

    @Test func aSongGivenBackMovesToTodaysEngineAndStaysThere() {
        let (router, classic, own, _) = makeRouter()
        router.load(flac, start: 5, next: flac2)
        router.unplayable(flac, start: 5)
        #expect(!router.isOnOwnEngine)
        #expect(classic.loadedSources == [flac] && classic.loadStarts == [5] && !classic.isPlaying)
        // The song after it is for the own engine: handed over at the end.
        #expect(classic.nextSource == nil)
        router.load(flac, start: 0, next: nil)
        #expect(!router.isOnOwnEngine)
        // Given back as the song lined up next: it waits for the end, on today's engine.
        router.load(flac2, start: 0, next: mp3)
        router.setNext(flac2)
        _ = own
    }

    @Test func aCrossfadedNextSongLeavesTheOwnEngineAtTheEnd() {
        let (router, classic, own, _) = makeRouter()
        router.load(flac, start: 0, next: nil)
        router.setNext(flac2, crossfade: Crossfade(length: 4, listedDuration: 100))
        #expect(own.nextSource == nil)
        own.send(.duration(100))
        own.send(.position(95))
        #expect(classic.loadedSources == [flac2])
    }

    @Test func theOwnEngineForEveryoneAndItsRule() throws {
        let suite = "n89.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // N87's switch, stored off by an earlier build: the own engine all the same, and the value goes.
        defaults.set(false, forKey: OwnEngineChoice.retiredSwitchKey)
        #expect(OwnEngineChoice.makeEngine(defaults: defaults) is EngineRouter)
        #expect(defaults.object(forKey: OwnEngineChoice.retiredSwitchKey) == nil)
        #expect(OwnEngineChoice.plays(flac, defaults: defaults))
        #expect(!OwnEngineChoice.plays(mp3, defaults: defaults))
        #expect(!OwnEngineChoice.plays(SongSource(url: flac.url, timing: .precise), defaults: defaults))
        defaults.set(4, forKey: CrossfadeSettings.secondsKey)
        #expect(!OwnEngineChoice.plays(flac, defaults: defaults))
    }
}
