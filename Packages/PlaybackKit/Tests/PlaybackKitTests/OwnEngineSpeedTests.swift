import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// N93: speed and pitch on Navinx's own engine, on FLAC tones written to disk (muted). The clock runs at the
/// speed asked for while the song's place stays in song time; the pitch mode is today's engine's.
@MainActor
@Suite(.serialized) struct OwnEngineSpeedTests {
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

    /// Song seconds per wall second over `span`, once the clock runs.
    private func measuredSpeed(_ engine: SampleEngine, over span: Duration = .milliseconds(1200)) async throws -> Double {
        let clock = ContinuousClock()
        let startPlace = try #require(engine.currentTime)
        let started = clock.now
        try await Task.sleep(for: span)
        let endPlace = try #require(engine.currentTime)
        return (endPlace - startPlace) / ((clock.now - started) / .seconds(1))
    }

    @Test func thePitchModeAndANewEnginesSpeed() {
        #expect(SampleEngine.pitchAlgorithm(preservesPitch: true) == .spectral)
        #expect(SampleEngine.pitchAlgorithm(preservesPitch: false) == .varispeed)
        // A new engine starts at 1×, the pitch kept.
        let (engine, _) = makeEngine()
        #expect(engine.outputSpeed == 1)
        #expect(engine.outputPitchAlgorithm == .spectral)
    }

    @Test(arguments: [0.5, 1.5, 2.0])
    func theSongsClockRunsAtTheSpeed(rate: Double) async throws {
        let (engine, log) = makeEngine()
        engine.setRate(Float(rate), preservesPitch: true)
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow && (engine.currentTime ?? 0) > 0.2 })
        #expect(engine.clockRate == Float(rate))
        #expect(engine.outputPitchAlgorithm == .spectral)
        let speed = try await measuredSpeed(engine)
        print("OwnEngineSpeedTests: \(rate)× measured \(speed) song seconds a second")
        #expect(abs(speed - rate) < 0.15 * rate)
        // The positions the engine tells stay song time (the lock screen, lyrics and scrobbles read them).
        let told = log.events.compactMap { if case .position(let seconds) = $0 { seconds } else { nil } }
        #expect(told.allSatisfy { $0 >= 0 && $0 <= 10 })
        engine.stop()
    }

    @Test func aSongAndTheOneLinedUpNextEndInWallTimeAtTwice() async throws {
        let (engine, log) = makeEngine()
        engine.setRate(2, preservesPitch: true)
        engine.load(try TestAudio.tone(seconds: 1.5), start: 0, next: try TestAudio.tone(seconds: 1.5, pitch: 660))
        let clock = ContinuousClock()
        let started = clock.now
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        let took = (clock.now - started) / .seconds(1)
        print("OwnEngineSpeedTests: 3 song seconds at 2× took \(took) s")
        // 1.5 s of wall time and a little to start: at 1× it would be over 3 s.
        #expect(took < 2.6)
        #expect(log.contains(.advanced))
        #expect(log.failures == 0)
    }

    @Test(arguments: [true, false])
    func pitchFollowingTheSpeedChangesTheModeWithoutLosingThePlace(usesReceiver: Bool) async throws {
        let (engine, log) = makeEngine(usesReceiver)
        engine.setRate(1.5, preservesPitch: true)
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.6 })
        let place = try #require(engine.currentTime)
        engine.setRate(1.5, preservesPitch: false)
        #expect(engine.outputPitchAlgorithm == .varispeed)
        // Back in from where it stood, and on at 1.5×.
        #expect((engine.currentTime ?? 0) >= place - 0.05)
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow && (engine.currentTime ?? 0) > place + 0.3 })
        #expect(engine.clockRate == 1.5)
        let speed = try await measuredSpeed(engine, over: .milliseconds(800))
        #expect(abs(speed - 1.5) < 0.25)
        #expect(log.failures == 0)
        engine.stop()
    }

    @Test func aSpeedChangedWhilePausedStaysPausedAndPlaysAtIt() async throws {
        let (engine, _) = makeEngine()
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.pause()
        let held = try #require(engine.currentTime)
        engine.setRate(2, preservesPitch: true)
        engine.setRate(2, preservesPitch: false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.clockRate == 0)
        #expect(!engine.isSoundingNow)
        #expect(abs((engine.currentTime ?? 0) - held) < 0.05)
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.clockRate == 2 && engine.isSoundingNow })
        #expect(engine.outputPitchAlgorithm == .varispeed)
        engine.stop()
    }

    /// N90's new sound output keeps the speed and the pitch mode.
    @Test func aNewSoundOutputKeepsTheSpeedAndPitchMode() async throws {
        let (engine, log) = makeEngine()
        engine.setRate(1.5, preservesPitch: false)
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.3 })
        engine.breakOutputForTests()
        #expect(await eventually(.seconds(5)) { engine.outputRenewals == 1 && engine.isSoundingNow })
        #expect(engine.outputSpeed == 1.5)
        #expect(engine.clockRate == 1.5)
        #expect(engine.outputPitchAlgorithm == .varispeed)
        #expect(log.failures == 0)
        // And a media-services reset's.
        engine.resetMediaServices()
        #expect(engine.outputSpeed == 1.5)
        #expect(engine.outputPitchAlgorithm == .varispeed)
    }
}
