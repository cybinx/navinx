import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// Navinx's own engine (N87) on FLAC tones written to disk, through both sets of renderer calls.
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
        print("N90PROBE receiver=\(usesReceiver) renewals=\(engine.outputRenewals) elapsed=\(elapsed) place=\(place)")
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

    private func oggFile() throws -> URL {
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).ogg")
        try Data("OggS".utf8 + [UInt8](repeating: 0, count: 200)).write(to: url)
        return url
    }

    private func failures(_ log: Log) -> Int {
        log.events.count { if case .failed = $0 { true } else { false } }
    }

    /// N97: a song that can't play is asked for in another form, and goes on in it where it stood.
    @Test func aStandInTakesOverWhereTheSongStood() async throws {
        let (engine, log) = makeEngine(true)
        let (other, whole, after) = (try oggFile(), try tone(5), try tone(3))
        var asked: [(SongSource, Bool)] = []
        engine.standIn = {
            asked.append(($0, $1))
            return SongSource(url: whole)
        }
        engine.load(other, start: 2, next: nil)
        engine.setNext(SongSource(url: after), crossfade: Crossfade(length: 1, listedDuration: 5))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        #expect(asked.count == 1 && asked.first?.0.url == other && asked.first?.1 == true)
        #expect((engine.currentTime ?? 0) >= 2 && log.durations == [5])
        // The song lined up next is still lined up, crossfaded.
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(engine.isOverlapping && log.durations.last == 3)
        #expect(failures(log) == 0 && !log.contains(.playing(false)))
        engine.stop()
    }

    /// Lined up next, its stand-in is lined up in its place, before the end; each is asked for once.
    @Test func aStandInIsLinedUpForTheNextSong() async throws {
        let (engine, log) = makeEngine(true)
        let other = try oggFile()
        let whole = try tone(3)
        var asked: [Bool] = []
        engine.standIn = {
            asked.append($1)
            return $0.url == other ? SongSource(url: whole) : nil
        }
        engine.load(try tone(1.5), start: 0, next: other)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) && engine.isSoundingNow })
        #expect(asked == [false] && log.durations.last == 3)
        #expect(!log.contains(.ended) && failures(log) == 0)
        engine.stop()
    }

    /// With nothing to play in its place the song fails, once; as the song lined up next the current one ends as if
    /// alone (the player then starts it, and it fails).
    @Test func withNoStandInTheSongFails() async throws {
        let (engine, log) = makeEngine(true)
        let other = try oggFile()
        var asked = 0
        engine.standIn = { _, _ in
            asked += 1
            return nil
        }
        engine.load(other, start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { failures(log) == 1 })
        #expect(asked == 1 && log.contains(.playing(false)) && engine.hasItem)
        log.events = []
        engine.load(try tone(0.5), start: 0, next: other)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(asked == 2 && !log.contains(.advanced) && failures(log) == 0)
    }

    /// N97: the feed reads up to 30 s ahead, so a downloaded song damaged near its start stops the feed while the one
    /// before it still plays: that one plays on, and the damaged one's stand-in follows it.
    @Test func aNextSongThatBreaksWhileTheCurrentOnePlaysDoesntStopIt() async throws {
        let (engine, log) = makeEngine(true)
        // AAC whose packets turn to nonsense, and which then breaks off (N124: damage alone plays as up to 3 s of silence).
        let broken = try TestAudio.directory().appending(path: "\(UUID().uuidString).m4a")
        var sound = try Data(contentsOf: try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 12))
        let audio = try #require(sound.range(of: Data("mdat".utf8)))
        sound = sound.prefix((audio.upperBound + sound.count) / 2) + Data(repeating: 0xFF, count: 4000)
        try sound.write(to: broken)
        let current = try tone(2.5)
        let whole = try tone(3)
        var asked: [(URL, Bool)] = []
        engine.standIn = {
            asked.append(($0.url, $1))
            return SongSource(url: whole)
        }
        engine.load(current, start: 0, next: broken)
        engine.play()
        #expect(await eventually(.seconds(5)) { asked.count == 1 })
        #expect(asked.first?.0 == broken && asked.first?.1 == false && !log.contains(.advanced))
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) && engine.isSoundingNow })
        #expect(log.durations.last == 3 && failures(log) == 0 && !log.contains(.playing(false)))
        engine.stop()
    }

    /// N92: an MP3 (its encoder's delay and padding trimmed) joins a WAV, both decoded by AudioToolbox.
    @Test func anMP3PlaysThroughAndJoinsAWAV() async throws {
        let (engine, log) = makeEngine(true)
        let mp3 = try ToolboxDecodingTests.mp3
        let wav = try ToolboxDecodingTests.pcm("wav", bits: 16, channels: 2, seconds: 0.5)
        engine.load(mp3, start: 0, next: wav)
        #expect(await eventually(.seconds(5)) { log.durations.first.map { abs($0 - Double(120 * 1152 - 1152) / 44100) < 0.001 } ?? false })
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(await eventually(.seconds(5)) { log.contains(.ended) })
        #expect(!log.events.contains { if case .failed = $0 { true } else { false } })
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

/// N90: a renderer that has failed is never used again. Before N90 the own engine kept its one renderer for the
/// app's life, so after a failure (in the car: a start in the background, an interruption) every song failed until
/// Navinx was closed and opened again.
@MainActor
@Suite(.serialized) struct FailedOutputTests {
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

    @Test(arguments: [true, false])
    func aRendererThatFailsUnderASongIsReplacedAndTheSongPlaysOn(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        var sessions = 0
        engine.onNewOutput = { sessions += 1 }
        engine.load(try TestAudio.tone(seconds: 2), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.breakOutputForTests()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(engine.outputRenewals == 1)
        // The session is asked for again before the new renderer starts.
        #expect(sessions == 1)
        #expect(log.failures == 0)
    }

    @Test func aPausedSongWhoseRendererFailedPlaysOnANewOne() async throws {
        let (engine, log) = makeEngine()
        engine.load(try TestAudio.tone(seconds: 1), start: 0, next: nil)
        #expect(await eventually(.seconds(5)) { engine.hasItem && engine.currentTime == 0 })
        try await Task.sleep(for: .milliseconds(300))
        engine.breakOutputForTests()
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(engine.outputRenewals == 1)
        #expect(log.failures == 0)
    }

    @Test func aSongStartedAfterTheRendererFailedGetsANewOne() async throws {
        let (engine, log) = makeEngine()
        engine.breakOutputForTests()
        engine.load(try TestAudio.tone(seconds: 0.5), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(engine.outputRenewals == 1)
        #expect(log.failures == 0)
    }

    @Test func aRendererFailingAgainFailsTheSongOnceAndTheNextStartPlays() async throws {
        let (engine, log) = makeEngine()
        var breaksNewOnes = true
        engine.onNewOutput = { if breaksNewOnes { engine.breakOutputForTests() } }
        engine.load(try TestAudio.tone(seconds: 3), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.breakOutputForTests()
        // One new renderer by itself; that one failing too, the song fails (as any failed song: it stops) once.
        #expect(await eventually(.seconds(5)) { log.failures == 1 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.failures == 1)
        // The next start (the player's Play, a tap in the car) is on a new renderer, which works.
        breaksNewOnes = false
        log.events = []
        engine.load(try TestAudio.tone(seconds: 0.5), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }
}

/// N91: what a source is and its gain don't make it another song; the ahead limit by bytes as well as seconds.
@Suite struct EngineSeamTests {
    @Test func aSourceIsTheSameWhateverIsKnownOfIt() {
        let url = URL(string: "https://music.example/rest/stream?id=a")!
        let plain = SongSource(url: url)
        let known = SongSource(
            url: url, kind: .untouched(suffix: "flac", contentType: "audio/flac"), gain: 0.5
        )
        #expect(plain == known)
        #expect(plain.kind == .untouched(suffix: nil, contentType: nil) && plain.gain == 1)
        #expect(SongSource(url: URL(fileURLWithPath: "/tmp/a.flac")).kind == .file)
        #expect(SongSource.Kind.stream(.init(format: "raw"), suffix: "flac", contentType: nil, listedDuration: 200)
            == .untouched(suffix: "flac", contentType: nil))
        #expect(SongSource.Kind.stream(.init(maxBitRate: 192, format: "mp3"), suffix: "flac", contentType: nil, listedDuration: 200)
            == .transcoded(format: "mp3", listedDuration: 200))
    }

    @Test func theFeedStopsAtThirtySecondsOrSixteenMegabytes() {
        let cd = SongFormat(sampleRate: 44100, channels: 2, channelLayout: FLACFormat.channelLayout(2), frameCount: 0)
        #expect(SampleLine.aheadSeconds(cd) == 30)
        let surround = SongFormat(sampleRate: 192_000, channels: 6, channelLayout: FLACFormat.channelLayout(6), frameCount: 0)
        let seconds = SampleLine.aheadSeconds(surround)
        #expect(abs(seconds - Double(16 << 20) / Double(192_000 * 6 * 4)) < 0.001)
        #expect(seconds < 4)
    }
}
