import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// N99 (D384): a downloaded fragmented MP4 plays on the own engine through `AudioFile`: its exact length, the encoder's
/// delay trimmed, sample-exact seeks, a gapless join and a crossfade, nothing asked from the server.
/// Two fixtures, no music: `fragmented-sweep.m4a` (N98: AAC 128 kbps from the system's encoder, `moov` with `mvex`,
/// then five `moof`/`mdat` pairs) and `fragmented-flac.m4a` (N99: a 2.5 s sweep, FLAC 16-bit stereo 44.1 kHz from
/// `afconvert`, its 24 frames wrapped as `fLaC`/`dfLa` in five fragments by a script of our own: the layout of `api`'s
/// files, the last block shorter than the rest).
@Suite struct FragmentedFileTests {
    struct Sample: Sendable, CustomStringConvertible {
        var name: String
        var frames: Int64
        var priming: Int64
        var packets: Int64
        var description: String { name }
    }

    static let aac = Sample(name: "fragmented-sweep.m4a", frames: 177_088, priming: 2112, packets: 175)
    /// FLAC's own count (STREAMINFO): the system's reading counts the last block whole (110,592).
    static let flac = Sample(name: "fragmented-flac.m4a", frames: 110_250, priming: 0, packets: 24)

    static func url(_ sample: Sample) throws -> URL { try ToolboxDecodingTests.fixture(sample.name) }

    /// The song opened as the engine opens a downloaded file.
    static func open(_ sample: Sample) async throws -> FragmentedFileSong {
        let picked = try await PickedSong(bytes: SongBytes(url: try url(sample)), named: nil).picked()
        return try #require(picked as? FragmentedFileSong)
    }

    @Test(arguments: [aac, flac])
    func itsLengthIsExactAndTheEncodersDelayIsTrimmed(sample: Sample) async throws {
        #expect(AudioContainer.head(ofFile: try Self.url(sample)).flatMap(AudioContainer.sniff) == .mp4)
        let song = try await Self.open(sample)
        let file = try await song.file()
        #expect(file.packetCount == sample.packets)
        #expect(file.priming == sample.priming)
        let format = try await song.open()
        #expect(format.frameCount == sample.frames)
        #expect(format.sampleRate == 44100 && format.channels == 2)
        // Every frame, against the system's own reading of the file.
        let reference = try TestAudio.reference(try Self.url(sample))
        #expect(reference.count >= Int(sample.frames) * 2)
        let reader = try await song.makeReader()
        var decoded: [Float] = []
        var expected: Int64 = 0
        while let piece = try await reader.read() {
            #expect(piece.frame == expected)
            expected += Int64(piece.count)
            decoded += piece.samples
        }
        #expect(decoded.count == Int(sample.frames) * 2)
        let difference = ToolboxDecodingTests.largestDifference(decoded[...], reference[...])
        #expect(difference < 1e-5, "\(difference)")
    }

    @Test(arguments: [aac, flac], [0, 1, 1023, 1024, 4608, 45_877, 100_000, 108_000])
    func aSeekLandsSampleExact(sample: Sample, target: Int) async throws {
        let song = try await Self.open(sample)
        let reference = try TestAudio.reference(try Self.url(sample))
        let reader = try await song.makeReader()
        // Somewhere else first, as a run that seeks twice.
        try await reader.seek(to: 90_000)
        _ = try await reader.read()
        try await reader.seek(to: Int64(target))
        let piece = try #require(try await reader.read())
        #expect(piece.frame == Int64(target))
        let count = min(piece.samples.count, 2048 * 2, (Int(sample.frames) - target) * 2)
        let difference = ToolboxDecodingTests.largestDifference(piece.samples.prefix(count), reference[(target * 2)...].prefix(count))
        #expect(difference < 1e-5, "\(difference)")
    }

    /// A plain M4A downloaded still goes to `ToolboxSong`.
    @Test func aPlainDownloadedM4AIsNotTakenForOne() async throws {
        let url = try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 1)
        let picked = try await PickedSong(bytes: SongBytes(url: url), named: nil).picked()
        #expect(picked is ToolboxSong)
    }

    @Test func aFLACsBlockSizeAndCountAreReadFromItsCookie() throws {
        let file = try FragmentedFile(url: try Self.url(Self.flac))
        let blocks = try #require(FragmentedFile.flacBlocks(file.cookie))
        #expect(blocks.size == 4608 && blocks.total == 110_250)
        // A FLAC of varying block sizes isn't taken (its packets' places aren't arithmetic).
        var varying = file.cookie
        varying[12 + 4] = 0x10   // the smallest block 4096, the largest 4608
        #expect(FragmentedFile.flacBlocks(varying) == nil)
    }
}

/// N99: the fragmented downloads on the own engine with its renderer (muted).
@MainActor
@Suite(.serialized) struct FragmentedFileEngineTests {
    private final class Log {
        var events: [AudioEngineEvent] = []
        var durations: [TimeInterval] { events.compactMap { if case .duration(let seconds) = $0 { seconds } else { nil } } }
        var failures: Int { events.filter { if case .failed = $0 { true } else { false } }.count }
        func contains(_ event: AudioEngineEvent) -> Bool { events.contains(event) }
    }

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var pieces: [SampleLine.Sent] = []
        func add(_ piece: SampleLine.Sent) { lock.withLock { pieces.append(piece) } }
        var all: [SampleLine.Sent] { lock.withLock { pieces } }
    }

    private func makeEngine() -> (SampleEngine, Log, Sent, given: () -> Int) {
        let engine = SampleEngine(usesReceiver: true)
        engine.volume = 0
        let log = Log()
        let sent = Sent()
        var given = 0
        engine.onEvent = { log.events.append($0) }
        engine.standIn = { _, _ in
            given += 1
            return nil
        }
        engine.watchForTests = { sent.add($0) }
        return (engine, log, sent, { given })
    }

    /// Played through and joined to a WAV with no gap: the WAV's first sample right after the song's last.
    @Test(arguments: [FragmentedFileTests.aac, FragmentedFileTests.flac])
    func itPlaysThroughAndJoinsTheNextSongGapless(sample: FragmentedFileTests.Sample) async throws {
        let (engine, log, sent, given) = makeEngine()
        let wav = try ToolboxDecodingTests.pcm("wav", bits: 16, channels: 2, seconds: 0.5)
        let length = Double(sample.frames) / 44100
        engine.load(try FragmentedFileTests.url(sample), start: 0, next: wav)
        #expect(await eventually(.seconds(5)) { log.durations.first == length })
        engine.play()
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(await eventually(.seconds(5)) { log.contains(.ended) })
        #expect(log.failures == 0 && given() == 0)
        let pieces = sent.all
        for (before, after) in zip(pieces, pieces.dropFirst()) {
            let end = before.stamp + CMTime(value: Int64(before.count), timescale: CMTimeScale(before.format.sampleRate))
            #expect(CMTimeCompare(end, after.stamp) == 0)
        }
        let songFrames = pieces.filter { $0.stamp.seconds < length }.reduce(0) { $0 + $1.count }
        #expect(Int64(songFrames) == sample.frames)
    }

    /// A seek, then a crossfade out of it (with its ReplayGain) into a FLAC tone of another channel count (converted
    /// for the overlap).
    @Test func itSeeksAndCrossfades() async throws {
        let (engine, log, _, given) = makeEngine()
        engine.load(SongSource(url: try FragmentedFileTests.url(FragmentedFileTests.aac), gain: 0.7), start: 0, next: nil)
        engine.setNext(SongSource(url: try TestAudio.tone(seconds: 2)), crossfade: Crossfade(length: 1, listedDuration: 4))
        engine.play()
        #expect(await eventually(.seconds(5)) { engine.isSoundingNow })
        engine.seek(to: 1.5)
        #expect(engine.currentTime == 1.5)
        #expect(await eventually(.seconds(10)) { log.contains(.advanced) })
        #expect(await eventually(.seconds(10)) { log.contains(.ended) })
        // The length is told at every start and seek: once or twice for the first song (the seek can come before the
        // start's is heard), always the exact one, then the next song's.
        let first = log.durations.dropLast()
        #expect(first.count == 1 || first.count == 2)
        #expect(first.allSatisfy { $0 == 177_088.0 / 44100 } && log.durations.last == 2)
        #expect(log.failures == 0 && given() == 0)
    }
}
