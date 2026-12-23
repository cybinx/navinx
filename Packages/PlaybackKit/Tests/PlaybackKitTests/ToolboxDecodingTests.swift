import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// The own engine's AudioToolbox decoder (N92): PCM in WAV, AIFF and CAF written by the system, and an MP3 cut
/// from a CC0 song (Komiku, "Friends, 2018", the Internet Archive's VBR MP3, LAME header kept: `docs/log/N92.md`),
/// against the system's own reading of the same files (`AVAudioFile`).
@Suite struct ToolboxDecodingTests {
    let queue = DispatchQueue(label: "test.toolbox")

    static func fixture(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    }

    static var mp3: URL { get throws { try fixture("komiku-friends-2018-cc0.mp3") } }

    /// The MP3 without its Xing/LAME frame: no count and no encoder delay in it.
    static func bareMP3() throws -> URL {
        var bytes = Array(try Data(contentsOf: mp3))
        let tags = Int(AudioContainer.tagLength(bytes))
        let header = try #require(MPEGFrames.mp3Frame(bytes, at: tags))
        bytes.removeSubrange(tags..<(tags + header.length))
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).mp3")
        try Data(bytes).write(to: url)
        return url
    }

    /// `seconds` of a tone as PCM in a WAV, AIFF or CAF file, as the system writes it.
    static func pcm(
        _ suffix: String, bits: Int, isFloat: Bool = false, channels: Int, sampleRate: Double = 44100, seconds: Double = 2
    ) throws -> URL {
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).\(suffix)")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: isFloat, AVLinearPCMIsBigEndianKey: suffix == "aiff",
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        var seed: UInt32 = 99
        for channel in 0..<channels {
            for frame in 0..<Int(frames) {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Float(Int32(bitPattern: seed) >> 16) / 32768 * 0.01
                buffer.floatChannelData?[channel][frame] = 0.3 * sin(2 * .pi * 330 * Float(channel + 1) * Float(frame) / Float(sampleRate)) + noise
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// The song opened through the engine's picking, as the engine opens it.
    static func open(_ bytes: SongBytes) async throws -> (ToolboxSong, ToolboxInfo) {
        let picked = try await PickedSong(bytes: bytes, named: nil).picked()
        let song = try #require(picked as? ToolboxSong)
        return (song, try await song.info())
    }

    /// Every frame from `frame` on, checking the pieces follow each other.
    static func decode(_ song: ToolboxSong, from frame: Int64 = 0) async throws -> [Float] {
        let reader = try await song.makeReader()
        try await reader.seek(to: frame)
        var samples: [Float] = []
        var expected = frame
        while let piece = try await reader.read() {
            #expect(piece.frame == expected)
            expected += Int64(piece.count)
            samples += piece.samples
        }
        return samples
    }

    static func largestDifference(_ one: ArraySlice<Float>, _ other: ArraySlice<Float>) -> Float {
        zip(one, other).reduce(0) { max($0, abs($1.0 - $1.1)) }
    }

    @Test(arguments: [
        ("wav", 8, false, 1), ("wav", 16, false, 2), ("wav", 24, false, 2), ("wav", 32, false, 1), ("wav", 32, true, 2),
        ("aiff", 16, false, 2), ("aiff", 24, false, 1), ("aiff", 8, false, 2), ("caf", 32, true, 2), ("wav", 16, false, 6),
    ])
    func pcmDecodesBitForBitAsTheSystemDoes(suffix: String, bits: Int, isFloat: Bool, channels: Int) async throws {
        let url = try Self.pcm(suffix, bits: bits, isFloat: isFloat, channels: channels)
        let reference = try TestAudio.reference(url)
        let (song, info) = try await Self.open(SongBytes(url: url))
        #expect(info.format.channels == channels)
        #expect(info.format.frameCount == Int64(reference.count / channels))
        #expect(info.isLengthExact)
        let decoded = try await Self.decode(song)
        #expect(decoded.count == reference.count)
        #expect(decoded == reference)
        // A seek lands on the exact frame.
        let target = 44100 + 777
        let from = try await Self.decode(song, from: Int64(target))
        #expect(Array(from.prefix(4096 * channels)) == Array(reference[(target * channels)...].prefix(4096 * channels)))
    }

    /// The MP3's LAME header gives its encoder delay and padding: the song is exactly what the system's reading
    /// keeps (120 frames of 1152, less 576 and 576).
    @Test func anMP3IsTrimmedToItsHeadersLengthAndDecodesAsTheSystemDoes() async throws {
        let url = try Self.mp3
        let reference = try TestAudio.reference(url)
        let (song, info) = try await Self.open(SongBytes(url: url))
        #expect(info.container == .mp3)
        #expect(info.priming == 576)
        #expect(info.format.frameCount == 120 * 1152 - 576 - 576)
        #expect(info.format.frameCount == Int64(reference.count / 2))
        #expect(info.isLengthExact)
        let decoded = try await Self.decode(song)
        #expect(decoded.count == reference.count)
        #expect(Self.largestDifference(decoded[...], reference[...]) < 1e-6)
    }

    @Test func anMP3WithoutItsHeaderKeepsEveryFrame() async throws {
        let url = try Self.bareMP3()
        let reference = try TestAudio.reference(url)
        let (song, info) = try await Self.open(SongBytes(url: url))
        #expect(info.priming == 0)
        #expect(!info.isLengthExact)
        #expect(abs(info.format.frameCount - 120 * 1152) < 1152 * 6)
        let decoded = try await Self.decode(song)
        #expect(decoded.count == 120 * 1152 * 2)
        #expect(decoded.count == reference.count)
        #expect(Self.largestDifference(decoded[...], reference[...]) < 1e-6)
    }

    /// A downloaded MP3 seeks exactly: its frames are found by their headers.
    @Test(arguments: [0, 1, 1151, 1152, 5000, 60_000, 130_000])
    func anMP3SeekOnAFileIsExact(target: Int) async throws {
        let url = try Self.mp3
        let reference = try TestAudio.reference(url)
        let (song, _) = try await Self.open(SongBytes(url: url))
        let reader = try await song.makeReader()
        try await reader.seek(to: Int64(target))
        let piece = try #require(try await reader.read())
        #expect(piece.frame == Int64(target))
        #expect((reader as? ToolboxReader)?.isExact == true)
        let count = min(piece.samples.count, reference.count - target * 2)
        #expect(Self.largestDifference(piece.samples.prefix(count), reference[(target * 2)...].prefix(count)) < 1e-5)
    }

    /// A streamed MP3 seeks by its header's estimate where its bytes aren't here yet (D375), and exactly once
    /// they are.
    @Test func aStreamedMP3SeeksByEstimateUntilItsBytesAreHere() async throws {
        let url = try Self.mp3
        let reference = try TestAudio.reference(url)
        let connections = BlobConnections(queue: queue, blob: try Data(contentsOf: url))
        // Slow enough (about 6 s for the 63 KB) that the seek comes long before its bytes, even under load.
        connections.chunk = 2048
        connections.chunkDelay = 0.2
        let bytes = SongBytes(
            url: URL(string: "https://music.example/rest/stream?id=mp3")!, connections: connections,
            retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue
        )
        let (song, _) = try await Self.open(bytes)
        let target: Int64 = 120_000
        let reader = try #require(try await song.makeReader() as? ToolboxReader)
        try await reader.seek(to: target)
        #expect(!reader.isExact)
        let piece = try #require(try await reader.read())
        #expect(piece.frame == target)
        // Once every byte is here, the same seek is exact.
        _ = try await bytes.readFully(at: 0, count: connections.blob.count)
        let again = try #require(try await song.makeReader() as? ToolboxReader)
        try await again.seek(to: target)
        #expect(again.isExact)
        let exact = try #require(try await again.read())
        let count = min(exact.samples.count, reference.count - Int(target) * 2)
        #expect(Self.largestDifference(exact.samples.prefix(count), reference[(Int(target) * 2)...].prefix(count)) < 1e-5)
        bytes.close()
    }

    /// `seconds` of a tone encoded by the system: AAC, HE-AAC or ALAC in an M4A (or AAC in ADTS for `aac`).
    static func encoded(
        _ format: AudioFormatID, suffix: String = "m4a", channels: Int = 2, sampleRate: Double = 44100, bits: Int = 16,
        seconds: Double = 3
    ) throws -> URL {
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).\(suffix)")
        var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        if format == kAudioFormatAppleLossless { settings[AVEncoderBitDepthHintKey] = bits }
        if channels > 2, let layout = AVAudioChannelLayout(layoutTag: format == kAudioFormatAppleLossless
            ? kAudioChannelLayoutTag_AudioUnit_5_1 : kAudioChannelLayoutTag_MPEG_5_1_D) {
            settings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<channels {
            for frame in 0..<Int(frames) {
                buffer.floatChannelData?[channel][frame] = 0.3 * sin(2 * .pi * 220 * Float(channel + 1) * Float(frame) / Float(sampleRate))
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// The same M4A with its `moov` moved after its `mdat`, as some encoders write it.
    static func moovLast(_ url: URL) throws -> (url: URL, moovOffset: Int64) {
        let bytes = Array(try Data(contentsOf: url))
        var boxes: [(type: String, range: Range<Int>)] = []
        var at = 0
        while at + 8 <= bytes.count {
            let size = bytes[at..<(at + 4)].reduce(0) { ($0 << 8) | Int($1) }
            boxes.append((String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self), at..<(at + size)))
            at += size
        }
        let moov = try #require(boxes.first { $0.type == "moov" })
        var description = Array(bytes[moov.range])
        // Everything after the `moov` moves forward by its length: its chunk offsets with it.
        try MP4Layout.shiftChunkOffsets(&description, in: 0..<description.count, by: -Int64(moov.range.count))
        var out: [UInt8] = []
        for box in boxes where box.type != "moov" { out += bytes[box.range] }
        let offset = Int64(out.count)
        out += description
        let moved = try TestAudio.directory().appending(path: "\(UUID().uuidString).m4a")
        try Data(out).write(to: moved)
        return (moved, offset)
    }

    @Test(arguments: [
        (kAudioFormatMPEG4AAC, 2, 44100.0, 16), (kAudioFormatMPEG4AAC, 1, 48000.0, 16), (kAudioFormatMPEG4AAC_HE, 2, 44100.0, 16),
        (kAudioFormatAppleLossless, 2, 44100.0, 16), (kAudioFormatAppleLossless, 1, 96000.0, 24),
        (kAudioFormatAppleLossless, 6, 48000.0, 16), (kAudioFormatMPEG4AAC, 6, 48000.0, 16),
    ])
    func anM4ADecodesAsTheSystemDoes(format: AudioFormatID, channels: Int, sampleRate: Double, bits: Int) async throws {
        let url = try Self.encoded(format, channels: channels, sampleRate: sampleRate, bits: bits)
        let reference = try TestAudio.reference(url)
        let (song, info) = try await Self.open(SongBytes(url: url))
        #expect(info.container == .mp4)
        #expect(info.format.channels == channels)
        #expect(info.format.sampleRate == Int(sampleRate))
        #expect(info.isLengthExact)
        #expect(info.format.frameCount == Int64(reference.count / channels))
        let decoded = try await Self.decode(song)
        #expect(decoded.count == reference.count)
        let isLossless = format == kAudioFormatAppleLossless
        if isLossless { #expect(decoded == reference) } else { #expect(Self.largestDifference(decoded[...], reference[...]) < 1e-6) }
        // An exact seek, by the packet table.
        let target = Int(sampleRate) + 777
        let reader = try await song.makeReader()
        try await reader.seek(to: Int64(target))
        #expect((reader as? ToolboxReader)?.isExact == true)
        let piece = try #require(try await reader.read())
        #expect(piece.frame == Int64(target))
        let count = min(piece.samples.count, 2048 * channels)
        let expected = reference[(target * channels)...].prefix(count)
        if isLossless { #expect(Array(piece.samples.prefix(count)) == Array(expected)) }
        else {
            let difference = Self.largestDifference(piece.samples.prefix(count), expected)
            // HE-AAC's spectral band replication keeps state no preroll brings back exactly: 5e-5 (-86 dB) after a
            // seek, with 2 packets before it or 8.
            #expect(difference < (format == kAudioFormatMPEG4AAC_HE ? 1e-4 : 1e-5), "\(difference)")
        }
    }

    /// The encoder's delay and padding (AAC's 2112 frames, ALAC's none) are trimmed: the song is exactly as long as
    /// what was encoded.
    @Test func anM4AIsTrimmedToWhatWasEncoded() async throws {
        for format in [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatAppleLossless] {
            let (_, info) = try await Self.open(SongBytes(url: try Self.encoded(format, seconds: 2)))
            #expect(info.format.frameCount == 88200)
            #expect(info.priming == (format == kAudioFormatAppleLossless ? 0 : 2112 * (format == kAudioFormatMPEG4AAC_HE ? 2 : 1)))
        }
    }

    /// An M4A whose `moov` comes after its audio: the end is asked for first, then the audio, and it plays as the
    /// same file written the usual way.
    @Test func anM4AWithItsDescriptionLastFetchesTheEndFirst() async throws {
        // Long enough that its end is past what the first request brings meanwhile.
        let original = try Self.encoded(kAudioFormatMPEG4AAC, seconds: 60)
        let reference = try TestAudio.reference(original)
        let (url, moovOffset) = try Self.moovLast(original)
        #expect(try TestAudio.reference(url) == reference)
        let connections = BlobConnections(queue: queue, blob: try Data(contentsOf: url))
        connections.chunk = 4096
        connections.chunkDelay = 0.01
        let bytes = SongBytes(
            url: URL(string: "https://music.example/rest/stream?id=m4a")!, connections: connections,
            retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue
        )
        let (song, info) = try await Self.open(bytes)
        #expect(info.format.frameCount == Int64(reference.count / 2))
        let starts = queue.sync { connections.starts }
        #expect(starts.first == 0)
        #expect(starts.dropFirst().first == moovOffset, "\(starts)")
        let decoded = try await Self.decode(song)
        #expect(Self.largestDifference(decoded[...], reference[...]) < 1e-6)
        #expect(decoded.count == reference.count)
        bytes.close()
    }

    @Test func anADTSFileDecodesAndSeeksExactly() async throws {
        let url = try Self.encoded(kAudioFormatMPEG4AAC, suffix: "aac")
        let reference = try TestAudio.reference(url)
        let (song, info) = try await Self.open(SongBytes(url: url))
        #expect(info.container == .adts)
        #expect(abs(info.format.frameCount - Int64(reference.count / 2)) < 44100 / 2)
        let decoded = try await Self.decode(song)
        #expect(decoded.count == reference.count)
        #expect(Self.largestDifference(decoded[...], reference[...]) < 1e-6)
        let reader = try #require(try await song.makeReader() as? ToolboxReader)
        try await reader.seek(to: 50_000)
        #expect(reader.isExact)
        let piece = try #require(try await reader.read())
        let count = min(piece.samples.count, 4096)
        #expect(Self.largestDifference(piece.samples.prefix(count), reference[100_000...].prefix(count)) < 1e-5)
    }

    @Test func whatNoDecoderHereTakesIsGivenBack() async throws {
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).ogg")
        try Data("OggS".utf8 + [UInt8](repeating: 0, count: 200)).write(to: url)
        do {
            _ = try await PickedSong(bytes: SongBytes(url: url), named: nil).open()
            Issue.record("an Ogg file opened")
        } catch {
            #expect(PlayTrouble(error).isUnplayable)
        }
        #expect(AudioContainer.head(ofFile: url).flatMap(AudioContainer.sniff) == nil)
        #expect(AudioContainer.head(ofFile: try Self.mp3).flatMap(AudioContainer.sniff) == .mp3)
        #expect(AudioContainer.head(ofFile: try TestAudio.tone(seconds: 0.2)).flatMap(AudioContainer.sniff) == .flac)
    }

    /// What the listing (or a downloaded file's name) says; nil where the bytes alone decide, or for a transcode.
    @Test func theFormatsNamedForThisEngine() {
        let address = URL(string: "https://music.example/rest/stream?id=1")!
        func named(_ suffix: String?, _ type: String?) -> AudioContainer? {
            SongSource(url: address, kind: .untouched(suffix: suffix, contentType: type)).namedContainer
        }
        #expect(named("mp3", "audio/mpeg") == .mp3)
        #expect(named("wav", nil) == .wave)
        #expect(named("aiff", "audio/x-aiff") == .aiff)
        #expect(named(nil, "audio/flac") == .flac)
        #expect(named("m4a", "audio/mp4") == .mp4)
        #expect(named("aac", "audio/aac") == .adts)
        #expect(named("mp3", "audio/flac") == nil)
        #expect(named("ogg", "audio/ogg") == nil)
        #expect(named(nil, nil) == nil)
        #expect(SongSource(url: address, kind: .transcoded(format: "mp3", listedDuration: 100)).namedContainer == nil)
        #expect(SongSource(url: URL(filePath: "/tmp/a.MP3")).namedContainer == .mp3)
        #expect(SongSource(url: URL(filePath: "/tmp/a.opus")).namedContainer == nil)
    }

    /// N97: a downloaded MP3 whose first bytes say nothing (padding, or damage) opens by its name, as the system's
    /// player opened it; an Ogg under an MP3's name doesn't.
    @Test func aDownloadedMP3StartingWithNothingStillOpens() async throws {
        let padded = try TestAudio.directory().appending(path: "\(UUID().uuidString).mp3")
        try (Data(count: 700) + Data(contentsOf: try Self.mp3)).write(to: padded)
        let source = SongSource(url: padded)
        let opened = try await SongDecoders.decoder(for: source, bytes: SongBytes(url: padded)).open()
        #expect(opened.sampleRate == 44100 && opened.duration > 2)
        let ogg = try TestAudio.directory().appending(path: "\(UUID().uuidString).mp3")
        try Data(contentsOf: ToolboxDecodingTests.fixture("transcode-sweep-from-0.opus")).write(to: ogg)
        do {
            _ = try await SongDecoders.decoder(for: SongSource(url: ogg), bytes: SongBytes(url: ogg)).open()
            Issue.record("an Ogg opened as an MP3")
        } catch {
            #expect(PlayTrouble(error).isUnplayable)
        }
    }
}
