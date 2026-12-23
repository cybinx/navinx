import CoreAudioTypes
import Foundation

/// Decoded audio: `count` frames, channels interleaved, the first being the song's frame number `frame`.
struct PCMPiece: Sendable {
    var frame: Int64
    var count: Int
    var samples: [Float]
}

/// What a song is, once its decoder has opened it (N91): what the feed needs to stamp, join and limit it.
struct SongFormat: Sendable, Equatable {
    var sampleRate: Int
    var channels: Int
    /// The channels' order, as Core Audio names it: the sample buffers carry it.
    var channelLayout: AudioChannelLayoutTag
    /// The song's length in frames; 0 when it doesn't say.
    var frameCount: Int64

    var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / Double(sampleRate) : 0 }
    /// What a second of it takes on the renderer: 32-bit floats, every channel.
    var bytesPerSecond: Int { sampleRate * channels * MemoryLayout<Float>.size }

    // N124: what a file may say of itself; past these it's damage, and arithmetic on it would overflow.
    static let rates: ClosedRange<Double> = 1000...768_000
    /// Over two weeks at the highest rate.
    static let frameLimit: Int64 = 1 << 40
    /// The most frames in one packet (AAC has 1024 or 2048, ALAC 4096 as everyone writes it).
    static let packetFrameLimit: UInt32 = 1 << 16

    /// `rate` as a whole number of Hz, when it's one an engine can play.
    static func wholeRate(_ rate: Double) -> Int? {
        rates.contains(rate) && rate == rate.rounded() ? Int(rate) : nil
    }

    /// How many times `rate` is `base` (2 for HE-AAC over its core); 1 when they say nothing of the kind.
    static func scale(_ rate: Double, over base: Double) -> Int64 {
        let times = base > 0 ? (rate / base).rounded() : 1
        return (1...8).contains(times) ? Int64(times) : 1
    }

    /// `frames` of an estimate, within what a song can have.
    static func estimate(_ frames: Double) -> Int64 {
        frames > 0 ? Int64(min(frames, Double(frameLimit))) : 0
    }
}

/// One song's decoding for Navinx's own engine (N91): the seam every format goes through. Shared by the runs
/// of the feed that read the song (a start, then each seek, a join); each run reads through its own
/// `SongReader`. FLAC (`FLACSong`) is the only one so far; 1.1.3 adds the rest (`docs/plan-1.1.3.md`).
protocol SongDecoder: AnyObject, Sendable {
    /// What the song says about itself: read once and kept; a failure isn't kept, so the next call reads again.
    /// Throws `FLACTrouble.unplayable` (or another decoder's like it) for a song this engine can't play.
    func open() async throws -> SongFormat
    /// A reader for one run, standing at the song's first frame until `seek`.
    func makeReader() async throws -> any SongReader
    /// N94: the song's exact length, once it's known later than at the open (a transcode read to its end); nil
    /// until then, and for a song whose length the open gave.
    var settledDuration: TimeInterval? { get }
}

extension SongDecoder {
    var settledDuration: TimeInterval? { nil }
}

/// One run's way through a song: to a frame, then piece by piece.
protocol SongReader: AnyObject {
    var format: SongFormat { get }
    /// The next `read` starts exactly at `frame`.
    func seek(to frame: Int64) async throws
    /// The next piece, or nil at the song's end (or where a damaged file gives nothing more).
    func read() async throws -> PCMPiece?
}

extension ToolboxSong {
    /// N124: a song read from its first frame that gave none: a failure, not an end (repeated, it would start again and
    /// again at once).
    static var noAudio: PlayTrouble { unplayable("no readable audio") }
}

enum SongDecoders {
    /// The decoder for `source`'s bytes (N92): chosen by what they turn out to be when the song is opened
    /// (`PickedSong`). What none of them takes says it's unplayable then, and the engine asks for a
    /// stand-in (`AudioEngine.standIn`).
    /// N94: a transcode (`SongSource.Kind.transcoded`) is a `TranscodedSong`, read as it arrives; so is a stream
    /// asked for untouched that the server transcodes all the same (its own setting for the player), found out
    /// by its answer (`PickedSong`).
    static func decoder(for source: SongSource, bytes: SongBytes) -> any SongDecoder {
        guard !source.url.isFileURL else {
            return PickedSong(bytes: bytes, named: source.namedContainer, listedDuration: source.listedDuration)
        }
        if case .transcoded(_, let listedDuration) = source.kind {
            return TranscodedSong(
                bytes: bytes, listedDuration: listedDuration,
                named: AudioContainer.named(suffix: source.originalSuffix, contentType: nil)
            )
        }
        bytes.allowsSequential = true
        return PickedSong(bytes: bytes, named: source.namedContainer, listedDuration: source.listedDuration)
    }
}

extension SongSource {
    /// What the server's listing says the stream is, or a downloaded file's name (its suffix is the listing's); nil
    /// for a transcode.
    var namedContainer: AudioContainer? {
        switch kind {
        case .file: AudioContainer.named(suffix: url.pathExtension, contentType: nil)
        case .untouched(let suffix, let contentType): AudioContainer.named(suffix: suffix, contentType: contentType)
        case .transcoded: nil
        }
    }
}

/// A song whose decoder is chosen by its first bytes (N92), whatever its name: FLAC to `FLACSong`; MP3, WAV,
/// AIFF, CAF, MPEG-4 and ADTS to `ToolboxSong`. A song the engine can't play is logged as it's given back.
final class PickedSong: SongDecoder, @unchecked Sendable {
    let bytes: SongBytes
    /// What the listing named, for bytes that don't say (an MP3 starting with damage).
    let named: AudioContainer?
    /// The song's length in the server's listing, for a file that doesn't say its own (N124).
    let listedDuration: TimeInterval?
    private let lock = NSLock()
    private var picking: Task<any SongDecoder, any Error>?
    /// The decoder once picked (for `settledDuration`).
    private var chosen: (any SongDecoder)?

    init(bytes: SongBytes, named: AudioContainer?, listedDuration: TimeInterval? = nil) {
        self.bytes = bytes
        self.named = named
        self.listedDuration = listedDuration
    }

    func open() async throws -> SongFormat {
        do {
            return try await picked().open()
        } catch {
            let trouble = PlayTrouble(error)
            if trouble.isUnplayable {
                PlaybackLog.log.notice("own engine: a song can't be played as it is (\(trouble.message, privacy: .public))")
            }
            throw error
        }
    }

    func makeReader() async throws -> any SongReader {
        try await picked().makeReader()
    }

    var settledDuration: TimeInterval? {
        lock.withLock { chosen }?.settledDuration
    }

    /// The decoder, chosen once. A failure isn't kept: the next call looks again.
    func picked() async throws -> any SongDecoder {
        let task = lock.withLock { () -> Task<any SongDecoder, any Error> in
            if let picking { return picking }
            let task = Task<any SongDecoder, any Error> { try await self.pick() }
            picking = task
            return task
        }
        do {
            let decoder = try await task.value
            lock.withLock { chosen = decoder }
            return decoder
        } catch {
            lock.withLock { if picking == task { picking = nil } }
            throw error
        }
    }

    private func pick() async throws -> any SongDecoder {
        let head = try await bytes.readFully(at: 0, count: 12)
        // N94: the server transcodes it after all (no length, no ranges; its own setting for the player): read as a
        // transcode, from its bytes. Never asked again from a time: an address asking for the original may get
        // it back whole from its start, whatever `timeOffset` says.
        if bytes.isSequentialStream { return TranscodedSong(bytes: bytes, listedDuration: nil) { _ in false } }
        var container = AudioContainer.sniff(head)
        if container == nil {
            // After ID3v2 tags: an MP3, or a FLAC with a tag in front.
            let tags = AudioContainer.tagLength(head)
            if tags > 0, tags < AudioContainer.tagLimit {
                container = AudioContainer.sniff(try await bytes.readFully(at: tags, count: 12))
            }
        }
        // Ogg under another format's name is still Ogg.
        let isOgg = head.starts(with: Array("OggS".utf8))
        switch container ?? (isOgg ? nil : named) {
        case .flac: return FLACSong(bytes: bytes)
        // N99 (D384): a downloaded fragmented MPEG-4 through the system's file reading, which reads its fragments.
        case .mp4 where bytes.url.isFileURL:
            if try await MP4Layout.isFragmented(bytes) {
                try await MP4Tables.checkFragments(bytes)
                return FragmentedFileSong(url: bytes.url)
            }
            return ToolboxSong(bytes: bytes, container: .mp4)
        case let other?: return ToolboxSong(bytes: bytes, container: other, listedDuration: listedDuration)
        case nil: throw ToolboxSong.unplayable("not a format this engine plays")
        }
    }
}
