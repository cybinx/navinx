import AVFoundation
import CoreMedia
import Foundation
import SubsonicKit
import Testing
@testable import PlaybackKit

/// N95: crossfade's arithmetic on the own engine, with no sound: the curve, where an overlap starts, how two rates
/// fit, the mix, ReplayGain baked in, and the incoming song converted to the outgoing one's format.
@Suite struct SongOverlapTests {
    @Test func theCurveIsTodaysEqualPower() {
        let start = SongOverlap.levels(0), middle = SongOverlap.levels(0.5), end = SongOverlap.levels(1)
        #expect(start.outgoing == 1 && start.incoming == 0)
        #expect(abs(middle.outgoing - 0.70710677) < 1e-6 && abs(middle.incoming - 0.70710677) < 1e-6)
        #expect(abs(end.outgoing) < 1e-6 && end.incoming == 1)
        for step in 0...20 {
            let share = Double(step) / 20
            let levels = SongOverlap.levels(share)
            // Equal power: the new song at sin, the old at cos, of the share ×π/2.
            #expect(abs(levels.incoming - Float(sin(share * .pi / 2))) < 1e-6)
            #expect(abs(levels.outgoing - Float(cos(share * .pi / 2))) < 1e-6)
            #expect(abs(levels.incoming * levels.incoming + levels.outgoing * levels.outgoing - 1) < 1e-5)
        }
    }

    @Test func theOverlapStartsItsLengthBeforeTheEnd() {
        let song = SongFormat(sampleRate: 44100, channels: 2, channelLayout: FLACFormat.channelLayout(2), frameCount: 441_000)
        #expect(SongOverlap.startFrame(song, seconds: 6, listedDuration: 0, notBefore: 0) == 176_400)
        // At 1.5× a 6 s crossfade is 9 song seconds (the player hands in length × speed).
        #expect(SongOverlap.startFrame(song, seconds: 9, listedDuration: 0, notBefore: 0) == 44_100)
        // Never inside the song's own fade-in.
        #expect(SongOverlap.startFrame(song, seconds: 6, listedDuration: 0, notBefore: 200_000) == 200_000)
        // No count in the file: the listed length, as today's engine falls back to it.
        let unknown = SongFormat(sampleRate: 44100, channels: 2, channelLayout: FLACFormat.channelLayout(2), frameCount: 0)
        #expect(SongOverlap.startFrame(unknown, seconds: 2, listedDuration: 10, notBefore: 0) == 352_800)
        #expect(SongOverlap.startFrame(unknown, seconds: 2, listedDuration: 0, notBefore: 0) == nil)
        #expect(SongOverlap.startFrame(song, seconds: 0, listedDuration: 0, notBefore: 0) == nil)
    }

    @Test func theCutFitsBothRatesExactly() throws {
        let same = try #require(SongOverlap.cut(from: 1000, end: 45_100, outgoingRate: 44100, incomingRate: 44100))
        #expect(same == SongOverlap.Cut(lead: 0, outgoing: 44_100, incoming: 44_100))
        let other = try #require(SongOverlap.cut(from: 0, end: 264_601, outgoingRate: 44100, incomingRate: 48000))
        #expect(other.outgoing % 147 == 0 && other.lead < 147 && other.lead + other.outgoing == 264_601)
        // The incoming song's frames take exactly as long as the outgoing song's.
        #expect(Double(other.incoming) / 48000 == Double(other.outgoing) / 44100)
        #expect(SongOverlap.cut(from: 0, end: 100, outgoingRate: 44100, incomingRate: 48000) == nil)
        #expect(SongOverlap.cut(from: 500, end: 400, outgoingRate: 44100, incomingRate: 44100) == nil)
    }

    @Test func theMixTakesEachSongAtItsGainOnTheCurve() {
        var outgoing = [Float](repeating: 1, count: 8)  // 4 frames, stereo
        let incoming = [Float](repeating: 1, count: 8)
        SongOverlap.mix(&outgoing, incoming, channels: 2, at: 2, of: 4, gains: (0.5, 0.25))
        for frame in 0..<4 {
            let levels = SongOverlap.levels(Double(2 + frame) / 4)
            let expected = levels.outgoing * 0.5 + levels.incoming * 0.25
            #expect(abs(outgoing[frame * 2] - expected) < 1e-6 && outgoing[frame * 2 + 1] == outgoing[frame * 2])
        }
    }

    /// The gain is today's multiplier: off → 1; the tag and preamp; never above 1; capped by the peak when clipping
    /// is prevented, so a song's loudest sample stays within full scale once baked.
    @Test func replayGainIsBakedWithTodaysRules() {
        var settings = ReplayGainSettings()
        let tagged = ReplayGain(trackGain: -6, albumGain: -9, trackPeak: 0.9, albumPeak: 0.95)
        #expect(settings.multiplier(for: tagged) == 1)
        settings.mode = .track
        #expect(abs(settings.multiplier(for: tagged) - 0.501) < 0.001)
        settings.mode = .album
        #expect(abs(settings.multiplier(for: tagged) - 0.355) < 0.001)
        // A lossy song whose peak is over full scale, turned up by the preamp.
        settings.mode = .track
        settings.preamp = 12
        let hot = ReplayGain(trackGain: 0, trackPeak: 1.25)
        let capped = Float(settings.multiplier(for: hot))
        #expect(abs(capped - 0.8) < 0.0001)
        var samples: [Float] = [0.5, -1.25, 1.25, 0.1]
        SongOverlap.bake(&samples, gain: capped)
        #expect(samples.allSatisfy { abs($0) <= 1.0001 })
        #expect(abs(samples[0] - 0.4) < 1e-6)
        // Clipping not prevented: never louder than the file, as today's volume can't go above 1.
        settings.preventsClipping = false
        #expect(settings.multiplier(for: hot) == 1)
        var untouched: [Float] = [0.3, -0.7]
        SongOverlap.bake(&untouched, gain: 1)
        #expect(untouched == [0.3, -0.7])
    }

    /// A 48 kHz mono song coming in over a 44.1 kHz stereo one: converted for the overlap (both channels), then
    /// on in its own format from exactly the frame the overlap ended at.
    @Test func anIncomingSongOfAnotherFormatIsConvertedThenCarriesOnAsItIs() async throws {
        let incoming = SongFormat(sampleRate: 48000, channels: 1, channelLayout: FLACFormat.channelLayout(1), frameCount: 96_000)
        let outgoing = SongFormat(sampleRate: 44100, channels: 2, channelLayout: FLACFormat.channelLayout(2), frameCount: 441_000)
        let tone = (0..<96_000).map { Float(0.3 * sin(2 * .pi * 440 * Double($0) / 48000)) }
        let cut = try #require(SongOverlap.cut(from: 441_000 - 44_100, end: 441_000, outgoingRate: 44100, incomingRate: 48000))
        #expect(cut.lead == 0 && cut.outgoing == 44_100 && cut.incoming == 48_000)
        let head = try #require(OverlapHead(PieceCursor(ArrayReader(incoming, tone), at: 0), outgoing: outgoing, frames: cut.incoming))
        #expect(head.converts)
        var mixed: [Float] = []
        var done: Int64 = 0
        while done < cut.outgoing {
            let count = Int(min(4096, cut.outgoing - done))
            mixed += try await head.take(count)
            done += Int64(count)
        }
        #expect(mixed.count == 44_100 * 2)
        // Both channels carry the mono song, at its level (well inside the converter's edges).
        let middle = Array(mixed[(20_000 * 2)..<(24_000 * 2)])
        let left = stride(from: 0, to: middle.count, by: 2).map { middle[$0] }
        let right = stride(from: 1, to: middle.count, by: 2).map { middle[$0] }
        #expect(zip(left, right).allSatisfy { abs($0 - $1) < 1e-4 })
        #expect((left.map(abs).max() ?? 0) > 0.25)
        // The song then goes on as it is, from 1 s in: no frame lost or repeated.
        let rest = head.remainder()
        let piece = try #require(try await rest.read())
        #expect(piece.frame == 48_000)
        #expect(piece.samples[0] == tone[48_000])
    }

    @Test func aSameFormatSongNeedsNoConversion() throws {
        let format = SongFormat(sampleRate: 44100, channels: 2, channelLayout: FLACFormat.channelLayout(2), frameCount: 1000)
        let head = try #require(OverlapHead(PieceCursor(ArrayReader(format, []), at: 0), outgoing: format, frames: 100))
        #expect(!head.converts)
    }
}

/// A song already decoded, read in pieces of 1000 frames.
private final class ArrayReader: SongReader {
    let format: SongFormat
    private let samples: [Float]
    private var frame: Int64 = 0

    init(_ format: SongFormat, _ samples: [Float]) {
        self.format = format
        self.samples = samples
    }

    func seek(to frame: Int64) async throws { self.frame = frame }

    func read() async throws -> PCMPiece? {
        let channels = format.channels
        let total = Int64(samples.count / channels)
        guard frame < total else { return nil }
        let count = Int(min(1000, total - frame))
        let from = Int(frame) * channels
        let piece = PCMPiece(frame: frame, count: count, samples: Array(samples[from..<(from + count * channels)]))
        frame += Int64(count)
        return piece
    }
}

/// N95: crossfade on the own engine with its renderer, on FLAC tones written to disk (muted): when the overlap
/// starts, `.advanced` and the end; the samples mixed; the take-back of a next song changed; pause, seek and skip
/// inside an overlap; another rate; another speed; ReplayGain baked in.
@MainActor
@Suite(.serialized) struct OwnEngineCrossfadeTests {
    private final class Log {
        var events: [AudioEngineEvent] = []
        /// The song's place when `.advanced` came, when, and where on the timeline the song came in.
        var advancedAt: [(place: TimeInterval?, at: ContinuousClock.Instant, cameIn: TimeInterval?)] = []
        var failures: Int { events.filter { if case .failed = $0 { true } else { false } }.count }
        var advances: Int { events.filter { $0 == .advanced }.count }
        var durations: [TimeInterval] { events.compactMap { if case .duration(let seconds) = $0 { seconds } else { nil } } }
        func contains(_ event: AudioEngineEvent) -> Bool { events.contains(event) }
    }

    /// What went to the renderer, as it stands on the timeline.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [SampleLine.Sent] = []

        func add(_ piece: SampleLine.Sent) { lock.withLock { pieces.append(piece) } }
        var all: [SampleLine.Sent] { lock.withLock { pieces } }
        func clear() { lock.withLock { pieces.removeAll() } }

        /// One rate and channel count: a piece stamped before the end of what's there replaces everything from its
        /// stamp on, as a flush does.
        func stream(rate: Int, channels: Int) -> [Float] {
            var out: [Float] = []
            for piece in all {
                let index = Int((piece.stamp.seconds * Double(rate)).rounded()) * channels
                if out.count > index { out.removeLast(out.count - index) }
                if out.count < index { out.append(contentsOf: repeatElement(0, count: index - out.count)) }
                out.append(contentsOf: piece.samples[0..<(piece.count * channels)])
            }
            return out
        }
    }

    private let clock = ContinuousClock()

    private func makeEngine(
        _ usesReceiver: Bool = true, connections: any FeedConnections = FeedSession.shared
    ) -> (SampleEngine, Log, Sent) {
        let engine = SampleEngine(usesReceiver: usesReceiver, connections: connections)
        engine.volume = 0
        let log = Log()
        let sent = Sent()
        engine.onEvent = { [clock, unowned engine] event in
            log.events.append(event)
            if event == .advanced {
                let place = engine.currentTime
                log.advancedAt.append((place, clock.now, place.map { engine.timelineTime - $0 }))
            }
        }
        engine.watchForTests = { sent.add($0) }
        return (engine, log, sent)
    }

    private func fade(_ seconds: TimeInterval, listed: TimeInterval) -> Crossfade {
        Crossfade(length: seconds, listedDuration: listed)
    }

    private func close(_ left: ArraySlice<Float>, _ right: ArraySlice<Float>, within tolerance: Float = 1e-4) -> Bool {
        left.count == right.count && zip(left, right).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// The outgoing song's last `overlap` frames mixed with the incoming song's first, each at its gain.
    private func expectedMix(_ a: [Float], _ b: [Float], overlap: Int, gains: (Float, Float) = (1, 1)) -> [Float] {
        let start = a.count - overlap
        var out = a.map { $0 * gains.0 }
        for frame in 0..<overlap {
            let levels = SongOverlap.levels(Double(frame) / Double(overlap))
            out[start + frame] = a[start + frame] * gains.0 * levels.outgoing + b[frame] * gains.1 * levels.incoming
        }
        return out + b[overlap...].map { $0 * gains.1 }
    }

    /// The stream's last `frames` frames are `expected`'s (mono): what a restart from the playhead can't move.
    private func endsAs(_ stream: [Float], _ expected: [Float], frames: Int) -> Bool {
        stream.count >= frames && expected.count >= frames && close(stream.suffix(frames)[...], expected.suffix(frames)[...])
    }

    @Test(arguments: [true, false])
    func theOverlapStartsAdvancesAndEndsOnTime(usesReceiver: Bool) async throws {
        let (engine, log, sent) = makeEngine(usesReceiver)
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 2, pitch: 660)
        engine.load(SongSource(url: a, gain: 0.8), start: 0, next: nil)
        engine.setNext(SongSource(url: b, gain: 0.5), crossfade: fade(1, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        let started = clock.now
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        // `.advanced` as the overlap starts: the incoming song came in at 2 s on the timeline, and its clock stood
        // near 0 when it was told (a tick, 50 ms, on a Mac that isn't overloaded).
        let advanced = try #require(log.advancedAt.first)
        #expect(abs((advanced.cameIn ?? 0) - 2) < 0.001)
        #expect((advanced.place ?? 1) < 0.5, "told \(advanced.place ?? -1) s late")
        let stalls = log.events.filter { $0 == .buffering(true) }.count
        print("OwnEngineCrossfadeTests: .advanced at \((advanced.at - started) / .seconds(1)) s, ended at \((clock.now - started) / .seconds(1)) s (2 and 4 expected), \(stalls) waits for audio")
        #expect(log.durations == [3, 2])
        #expect(log.advances == 1 && log.failures == 0)
        // The samples: the overlap is the two songs on the curve, each at its gain (0.8, 0.5).
        let expected = expectedMix(try TestAudio.reference(a), try TestAudio.reference(b), overlap: 44100, gains: (0.8, 0.5))
        let stream = sent.stream(rate: 44100, channels: 1)
        #expect(endsAs(stream, expected, frames: 2 * 44100), "\(stream.count) frames, \(engine.systemFlushCount) restarts")
        if engine.systemFlushCount == 0 { #expect(stream.count == expected.count && close(stream[...], expected[...])) }
    }

    /// A 44.1 kHz mono song into a 48 kHz stereo one: converted for the overlap, then on in its own format.
    @Test func aCrossfadeIntoAnotherFormatIsConvertedAndJoinsExactly() async throws {
        let (engine, log, sent) = makeEngine()
        let a = try TestAudio.tone(seconds: 2.5)
        let b = try TestAudio.tone(seconds: 2, sampleRate: 48000, channels: 2, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1, listed: 2.5))
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.ended) || log.failures > 0 })
        #expect(log.failures == 0 && log.advances == 1)
        #expect(log.durations == [2.5, 2])
        let pieces = sent.all
        // Every buffer follows the one before with no gap or overlap, across the change of format.
        for (before, after) in zip(pieces, pieces.dropFirst()) {
            let end = before.stamp + CMTime(value: Int64(before.count), timescale: CMTimeScale(before.format.sampleRate))
            #expect(CMTimeCompare(end, after.stamp) == 0)
        }
        let mixed = pieces.filter { $0.format.sampleRate == 44100 && $0.stamp.seconds >= 1.5 }
        let carried = pieces.filter { $0.format.sampleRate == 48000 }
        #expect(mixed.reduce(0) { $0 + $1.count } == 44100)
        #expect(abs((carried.first?.stamp.seconds ?? 0) - 2.5) < 1e-9)
        #expect(carried.reduce(0) { $0 + $1.count } == 48000)
    }

    /// The take-back: a song lined up to crossfade, changed for another before the overlap: what's queued of the
    /// old overlap is taken back from its start, and the new song comes in there instead.
    @Test(arguments: [true, false])
    func aCrossfadedNextChangedBeforeTheOverlapIsTakenBack(usesReceiver: Bool) async throws {
        let (engine, log, sent) = makeEngine(usesReceiver)
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 2, pitch: 660)
        let c = try TestAudio.tone(seconds: 1.5, pitch: 880)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1, listed: 3))
        engine.play()
        // Some of the old overlap in (a local route takes under a second ahead).
        #expect(await eventually(.seconds(6)) { sent.all.contains { $0.stamp.seconds >= 2.05 } })
        #expect(log.advances == 0)
        engine.setNext(SongSource(url: c), crossfade: fade(1, listed: 3))
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.advances == 1 && log.durations == [3, 1.5] && log.failures == 0)
        let expected = expectedMix(try TestAudio.reference(a), try TestAudio.reference(c), overlap: 44100)
        #expect(endsAs(sent.stream(rate: 44100, channels: 1), expected, frames: Int(1.5 * 44100)))
        print("OwnEngineCrossfadeTests: take-back, \(engine.systemFlushCount) restarts from the playhead")
    }

    /// A gapless join changed into a crossfade before it, and a crossfade back into a gapless join.
    @Test(arguments: [true, false])
    func aJoinAndAnOverlapTradePlaces(toCrossfade: Bool) async throws {
        let (engine, log, sent) = makeEngine()
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 2, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: toCrossfade ? nil : fade(1, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(6)) { sent.all.contains { $0.stamp.seconds >= 1.8 } })
        engine.setNext(SongSource(url: b), crossfade: toCrossfade ? fade(1, listed: 3) : nil)
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        #expect(log.advances == 1 && log.failures == 0 && log.durations == [3, 2])
        let ref = (try TestAudio.reference(a), try TestAudio.reference(b))
        let stream = sent.stream(rate: 44100, channels: 1)
        if toCrossfade {
            let expected = expectedMix(ref.0, ref.1, overlap: 44100)
            let differs = zip(stream, expected).enumerated().first { abs($0.element.0 - $0.element.1) > 1e-4 }?.offset
            print("OwnEngineCrossfadeTests: join → overlap: \(stream.count) frames against \(expected.count), first off at \(differs ?? -1), \(engine.systemFlushCount) restarts")
            #expect(endsAs(stream, expected, frames: 2 * 44100))
        } else {
            #expect(endsAs(stream, ref.0 + ref.1, frames: Int(2.5 * 44100)))
        }
    }

    /// The live check's catch: the outgoing song's bytes were closed as the overlap started, while the feed (ahead
    /// of the listener) still read them for the mix, and the song failed ("Playback stopped"). A file too big to be
    /// read in one go, with a long overlap.
    @Test func theOutgoingSongIsReadOnThroughTheOverlap() async throws {
        let (engine, log, _) = makeEngine()
        let a = try TestAudio.tone(seconds: 7, sampleRate: 96000, channels: 2, bits: 24)
        let b = try TestAudio.tone(seconds: 4, pitch: 660)
        engine.load(SongSource(url: a), start: 2, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(3, listed: 7))
        engine.play()
        #expect(await eventually(.seconds(15)) { log.contains(.ended) || log.failures > 0 })
        #expect(log.failures == 0 && log.advances == 1 && log.durations == [7, 4])
    }

    /// N97: the song going out breaks during the mix, when the one coming in is already the timeline's last: the broken
    /// one is replaced, not the healthy one.
    @Test func aSongThatBreaksWhileFadingOutIsTheOneReplaced() async throws {
        let (engine, log, _) = makeEngine()
        let broken = try TestAudio.directory().appending(path: "\(UUID().uuidString).m4a")
        // Nonsense from inside the mix on, and then nothing (N124: damage alone plays as up to 3 s of silence).
        var sound = try Data(contentsOf: ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 16))
        let start = try #require(sound.range(of: Data("mdat".utf8))).upperBound
        sound = sound.prefix(start + (sound.count - start) * 65 / 100) + Data(repeating: 0xFF, count: 4000)
        try sound.write(to: broken)
        let whole = try TestAudio.tone(seconds: 16), next = try TestAudio.tone(seconds: 8, pitch: 660)
        var asked: [(url: URL, isCurrent: Bool)] = []
        engine.standIn = {
            asked.append(($0.url, $1))
            return SongSource(url: whole)
        }
        engine.load(SongSource(url: broken), start: 9, next: nil)
        engine.setNext(SongSource(url: next), crossfade: fade(6, listed: 16))
        engine.play()
        #expect(await eventually(.seconds(15)) { log.contains(.ended) || log.failures > 0 })
        #expect(asked.count == 1 && asked.first?.url == broken && asked.first?.isCurrent == true, "\(asked)")
        #expect(log.failures == 0 && log.advances == 1 && log.durations.last == 8)
    }

    @Test func aPauseInsideTheOverlapEndsItAndPlayGoesOnWithTheNewSong() async throws {
        let (engine, log, sent) = makeEngine()
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 3, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1.5, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(6)) { log.advances == 1 })
        try await Task.sleep(for: .milliseconds(400))
        #expect(engine.isOverlapping)
        engine.pause()
        #expect(!engine.isOverlapping)
        let place = try #require(engine.currentTime)
        #expect(place > 0.2 && place < 1)
        let b0 = try TestAudio.reference(b)
        let frame = Int((place * 44100).rounded())
        // The new song alone from where it stood, at its full level, going in again (paused).
        #expect(await eventually(.seconds(5)) {
            let stream = sent.stream(rate: 44100, channels: 1)
            return stream.count > 4096 && frame + stream.count <= b0.count && close(stream[...], b0[frame..<(frame + stream.count)])
        })
        #expect(abs((engine.currentTime ?? 0) - place) < 0.01)
        engine.play()
        #expect(await eventually(.seconds(6)) { log.contains(.ended) })
        #expect(log.advances == 1 && log.failures == 0)
        if engine.systemFlushCount == 0 {
            let stream = sent.stream(rate: 44100, channels: 1)
            #expect(stream.count == b0.count - frame && close(stream[...], b0[frame...]))
        }
    }

    @Test func aSeekInsideTheOverlapPlaysTheNewSongAlone() async throws {
        let (engine, log, sent) = makeEngine()
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 3, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1.5, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(6)) { log.advances == 1 })
        engine.seek(to: 0.2)
        #expect(!engine.isOverlapping)
        #expect(await eventually(.seconds(6)) { log.contains(.ended) })
        #expect(log.advances == 1 && log.failures == 0)
        let b0 = try TestAudio.reference(b)
        #expect(endsAs(sent.stream(rate: 44100, channels: 1), b0, frames: b0.count - 8820))
    }

    @Test func aSkipInsideTheOverlapGoesToTheSongAfter() async throws {
        let (engine, log, _) = makeEngine()
        let a = try TestAudio.tone(seconds: 3), b = try TestAudio.tone(seconds: 3, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1.5, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(6)) { log.advances == 1 })
        // The player lines up the song after the new one, then Next.
        engine.setNext(SongSource(url: try TestAudio.tone(seconds: 1, pitch: 880)), crossfade: nil)
        engine.advanceToNext()
        #expect(log.advances == 2)
        #expect(!engine.isOverlapping)
        #expect(await eventually(.seconds(5)) { log.durations.last == 1 })
        #expect(await eventually(.seconds(5)) { log.contains(.ended) })
        #expect(log.failures == 0)
    }

    /// A seek into the outgoing song's last seconds: the next song starts there, its fade over what's left, as
    /// today's engine shortens it.
    @Test func aSeekIntoTheOverlapsPlaceShortensIt() async throws {
        let (engine, log, _) = makeEngine()
        let a = try TestAudio.tone(seconds: 5), b = try TestAudio.tone(seconds: 2, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1.5, listed: 5))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        engine.seek(to: 4.5)
        let sought = clock.now
        #expect(await eventually(.seconds(3)) { log.advances == 1 })
        #expect((clock.now - sought) < .milliseconds(600))
        #expect(await eventually(.seconds(5)) { log.contains(.ended) })
        #expect(log.durations.last == 2 && log.failures == 0)
    }

    /// A crossfade lined up after its overlap should have started (a queue changed late): it starts a little ahead
    /// of the playhead, over what's left, as today's engine starts one late.
    @Test func aCrossfadeLinedUpLateStartsOverWhatsLeft() async throws {
        let (engine, log, _) = makeEngine()
        let a = try TestAudio.tone(seconds: 4), b = try TestAudio.tone(seconds: 2, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(6)) { (engine.currentTime ?? 0) > 2.7 })
        engine.setNext(SongSource(url: b), crossfade: fade(1.5, listed: 4))
        #expect(await eventually(.seconds(3)) { log.advances == 1 })
        let place = try #require(log.advancedAt.first?.place)
        #expect(place < 0.5)
        #expect(await eventually(.seconds(5)) { log.contains(.ended) })
        #expect(log.durations.last == 2)
        #expect(log.failures == 0)
    }

    /// At 2× a 1 s crossfade is 2 song seconds of overlap: it still lasts 1 s, as today's.
    @Test func atTwiceTheSpeedTheOverlapIsTwiceAsLongInSongTime() async throws {
        let (engine, log, sent) = makeEngine()
        engine.setRate(2, preservesPitch: true)
        let a = try TestAudio.tone(seconds: 4), b = try TestAudio.tone(seconds: 3, pitch: 660)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1, listed: 4))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        let started = clock.now
        #expect(await eventually(.seconds(6)) { log.contains(.ended) })
        let took = (clock.now - started) / .seconds(1)
        print("OwnEngineCrossfadeTests: 4 + 3 − 2 song seconds at 2× took \(took) s (2.5 expected)")
        #expect(took < 3.4)
        #expect((log.advancedAt.first?.place ?? 1) < 0.5)
        #expect(abs((log.advancedAt.first?.cameIn ?? 0) - 2) < 0.001)
        let expected = expectedMix(try TestAudio.reference(a), try TestAudio.reference(b), overlap: 2 * 44100)
        #expect(endsAs(sent.stream(rate: 44100, channels: 1), expected, frames: 3 * 44100))
    }

    /// The song's gain is in its samples and the renderer gets the player's volume alone; new gains go in again
    /// from the playhead.
    @Test func theGainIsInTheSamplesAndANewOneGoesInAgain() async throws {
        let (engine, log, sent) = makeEngine()
        let a = try TestAudio.tone(seconds: 3)
        let ref = try TestAudio.reference(a)
        engine.load(SongSource(url: a, gain: 0.5), start: 0, next: nil)
        // Paused: the player's volume carries the song's gain (0.4 × 0.5); the renderer gets 0.4.
        engine.volume = 0.2
        #expect(abs(engine.outputVolume - 0.4) < 1e-6)
        engine.volume = 0
        engine.play()
        #expect(await eventually(.seconds(5)) { (engine.currentTime ?? 0) > 0.5 })
        let early = sent.stream(rate: 44100, channels: 1)
        engine.setSongGains(current: 0.25, next: nil)
        #expect(await eventually(.seconds(6)) { log.contains(.ended) })
        #expect(log.failures == 0)
        // The start at 0.5; the end, after the change went in a moment later, at 0.25.
        #expect(early.count > 22050 && close(early[0..<22050], ref[0..<22050].map { $0 * 0.5 }[...]))
        #expect(endsAs(sent.stream(rate: 44100, channels: 1), ref.map { $0 * 0.25 }, frames: 44100))
        // Once in, the renderer's volume is the player's again (paused: nothing heard).
        engine.load(SongSource(url: a, gain: 0.25), start: 0, next: nil)
        engine.volume = 0.1
        #expect(abs(engine.outputVolume - 0.4) < 1e-6)
        engine.volume = 0
        engine.stop()
    }

    // MARK: Transcodes (N94 and N95 merged)

    /// A server's transcode of the 4 s sweep (N94's fixtures), sent as a transcode is: no length, no ranges, in
    /// 4 KB chunks 10 ms apart. (All at once, the 4 s song is one 64 KB read and one piece: the feed is past the
    /// overlap's start before the next song is lined up, which a song of minutes never is.)
    private func transcodeServer(_ format: String) throws -> TranscodeServer {
        let server = TranscodeServer(queue: FeedSession.queue, streams: [0: try TranscodeFixtures.data(format, from: 0)])
        server.chunkDelay = 0.01
        return server
    }

    private func transcode(_ format: String) -> SongSource {
        let address = URL(string: "https://music.example/rest/stream?id=\(format)&maxBitRate=128&format=\(format)")!
        return SongSource(url: address, kind: .transcoded(format: format, listedDuration: 4))
    }

    /// Every buffer follows the one before with no gap or overlap.
    private func expectContiguous(_ pieces: [SampleLine.Sent]) {
        for (before, after) in zip(pieces, pieces.dropFirst()) {
            let end = before.stamp + CMTime(value: Int64(before.count), timescale: CMTimeScale(before.format.sampleRate))
            #expect(CMTimeCompare(end, after.stamp) == 0, "\(end.seconds) then \(after.stamp.seconds)")
        }
    }

    /// Out of a transcode (MP3, no length until its end): the overlap starts the crossfade's length before the
    /// listed end (the server's `X-Content-Duration`, 4 s), and the incoming song (mono) is mixed in, then carries on.
    @Test func aTranscodeCrossfadesIntoTheNextSong() async throws {
        let (engine, log, sent) = makeEngine(connections: try transcodeServer("mp3"))
        let b = try TestAudio.tone(seconds: 2, pitch: 660)
        engine.load(transcode("mp3"), start: 0, next: nil)
        engine.setNext(SongSource(url: b), crossfade: fade(1, listed: 4))
        engine.play()
        #expect(await eventually(.seconds(15)) { log.contains(.ended) || log.failures > 0 })
        #expect(log.failures == 0 && log.advances == 1)
        #expect(log.durations.first == 4 && log.durations.last == 2)
        let advanced = try #require(log.advancedAt.first)
        #expect(abs((advanced.cameIn ?? 0) - 3) < 0.001)
        let pieces = sent.all
        expectContiguous(pieces)
        let mixed = pieces.filter { $0.format.channels == 2 && $0.stamp.seconds >= 3 - 1e-9 }
        let carried = pieces.filter { $0.format.channels == 1 }
        #expect(mixed.reduce(0) { $0 + $1.count } == 44100)
        #expect(abs((carried.first?.stamp.seconds ?? 0) - 4) < 1e-9)
        #expect(carried.reduce(0) { $0 + $1.count } == 44100)
        // After the overlap the incoming song is itself, from exactly the frame the overlap ended at.
        let rest = carried.flatMap { $0.samples[0..<$0.count] }
        #expect(close(rest[...], try TestAudio.reference(b)[44100...]))
    }

    /// Into a transcode (Opus, 48 kHz stereo, read as it arrives): its head is converted for the overlap from a
    /// 44.1 kHz mono song, then it carries on at its exact frame, and its exact length comes at its end.
    @Test func aSongCrossfadesIntoATranscode() async throws {
        let (engine, log, sent) = makeEngine(connections: try transcodeServer("opus"))
        let a = try TestAudio.tone(seconds: 3)
        engine.load(SongSource(url: a), start: 0, next: nil)
        engine.setNext(transcode("opus"), crossfade: fade(1, listed: 3))
        engine.play()
        #expect(await eventually(.seconds(15)) { log.contains(.ended) || log.failures > 0 })
        #expect(log.failures == 0 && log.advances == 1)
        #expect(log.durations.first == 3 && log.durations.last == 4)
        let pieces = sent.all
        expectContiguous(pieces)
        let mixed = pieces.filter { $0.format.sampleRate == 44100 && $0.stamp.seconds >= 2 - 1e-9 }
        let carried = pieces.filter { $0.format.sampleRate == 48000 }
        #expect(mixed.reduce(0) { $0 + $1.count } == 44100)
        #expect(abs((carried.first?.stamp.seconds ?? 0) - 3) < 1e-9)
        #expect(carried.reduce(0) { $0 + $1.count } == 192_000 - 48000)
    }
}
