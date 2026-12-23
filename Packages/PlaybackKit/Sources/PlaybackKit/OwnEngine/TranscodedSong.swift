import Foundation
import SubsonicKit

/// A decoder that can say whether a place's bytes are here (N94): a seek there plays at once; elsewhere it waits
/// for them, or (where the server takes `timeOffset`) the stream is asked for from that time.
protocol SongPlaces: AnyObject {
    func isHere(frame: Int64) async throws -> Bool
}

/// A song the server transcodes (Mobile and Wi-Fi Quality, or a format no Apple decoder plays, D373), played by
/// Navinx's own engine as its bytes arrive (N94). The server sends it in order with no length and no ranges
/// (`SongBytes`' sequential mode); its format is told by its first bytes: MP3 or AAC in ADTS through AudioToolbox
/// (`ToolboxSong`), Opus in Ogg through the engine's own page reader (`OggOpusSong`).
///
/// **Length:** the server's (`X-Content-Duration`) or the listing's until the stream has been read to its end, then
/// the exact one (`settledDuration`).
///
/// **Seeks and dropped connections:** where the server lists OpenSubsonic's `transcodeOffset`, a seek to a place
/// whose bytes aren't here, or a connection that breaks off, asks for the song again from that second
/// (`timeOffset`), and the samples before the exact place are decoded and dropped. Elsewhere a seek plays from the
/// bytes here or waits for them to arrive, and a broken connection is asked again from the stream's start (C68).
///
/// **N123:** a stream that ends well before the length listed was cut: it's asked again from there, and believed when it
/// ends there again (a listing can be wrong). A server may send the original instead of a transcode (Navidrome, for a
/// song within the quality limit) and then ignores `timeOffset`: told by the same length coming again, it's read
/// from its start and sought by range from then on.
final class TranscodedSong: SongDecoder, @unchecked Sendable {
    /// One stream of the song: from its start, or from a second (`timeOffset`).
    struct Part: @unchecked Sendable {
        /// The song's frame at the stream's first.
        var startFrame: Int64
        var inner: any SongDecoder
        var format: SongFormat
    }

    let bytes: SongBytes
    let listedDuration: TimeInterval?
    /// What the original file is listed as, for when the server sends that one and its first bytes don't say.
    private let named: AudioContainer?
    private let askSeeksByTime: @Sendable (URL) async -> Bool
    private let lock = NSLock()
    private var opening: Task<Part, any Error>?
    /// Where the next stream starts (after a restart), in song frames.
    private var nextStart: Int64 = 0
    private var firstFormat: SongFormat?
    private var exactFrames: Int64?
    private var timeSeeks: Bool?
    /// The stream from the song's start came with this length (the original, or a transcode the server kept).
    private var wholeLength: Int64?
    /// The server sends the original, whatever second is asked for (N123).
    private var isOriginal = false

    /// How often opening a stream is tried again after it broke off at once.
    static let openTries = 3
    /// A finished stream shorter than this that doesn't open holds no audio (under half a second of any).
    static let emptyLength: Int64 = 16 * 1024

    init(
        bytes: SongBytes, listedDuration: TimeInterval?, named: AudioContainer? = nil,
        seeksByTime: @escaping @Sendable (URL) async -> Bool = { await TranscodeOffsets.shared.supports($0) }
    ) {
        self.bytes = bytes
        self.listedDuration = listedDuration
        self.named = named
        askSeeksByTime = seeksByTime
        bytes.allowsSequential = true
        // A server taking `timeOffset` gets a broken stream asked for again from a time, not from its start.
        Task { [weak self, bytes] in
            guard let self, await self.seeksByTime() else { return }
            bytes.restartsOnDrop = true
        }
    }

    /// Whether the server takes `timeOffset` (asked once per song; the server's answer is kept per server).
    func seeksByTime() async -> Bool {
        if let known = lock.withLock({ timeSeeks }) { return known }
        let answer = await askSeeksByTime(bytes.url)
        lock.withLock { timeSeeks = answer }
        return answer
    }

    // MARK: SongDecoder

    func open() async throws -> SongFormat {
        format(of: try await currentPart())
    }

    func makeReader() async throws -> any SongReader {
        let part = try await currentPart()
        return TranscodedReader(song: self, part: part, inner: try await part.inner.makeReader())
    }

    var settledDuration: TimeInterval? {
        lock.withLock {
            guard let exactFrames, let rate = firstFormat?.sampleRate, rate > 0 else { return nil }
            return Double(exactFrames) / Double(rate)
        }
    }

    /// The song's format as known now: the listed length until the exact one is.
    func format(of part: Part) -> SongFormat {
        var format = part.format
        if let exact = lock.withLock({ exactFrames }) {
            format.frameCount = exact
        } else if let seconds = bytes.serverDuration ?? listedDuration, seconds > 0 {
            format.frameCount = Int64((seconds * Double(format.sampleRate)).rounded())
        } else {
            format.frameCount = 0
        }
        return format
    }

    /// A stream was read to its end at song frame `frame`: the song's exact length.
    func noteEnd(at frame: Int64) {
        guard frame > 0 else { return }
        lock.withLock { exactFrames = frame }
    }

    /// Whether an end at `frame` is well short of the length the server or the listing gives (N123).
    func endsShort(at frame: Int64) -> Bool {
        guard let rate = lock.withLock({ exactFrames == nil ? firstFormat?.sampleRate : nil }), rate > 0,
              let seconds = bytes.serverDuration ?? listedDuration, seconds > 0 else { return false }
        return seconds - Double(frame) / Double(rate) > max(5, seconds * 0.02)
    }

    /// Seeks go by time: the server takes `timeOffset`, and doesn't send the original.
    func seeksPartsByTime() async -> Bool {
        guard !lock.withLock({ isOriginal }) else { return false }
        return await seeksByTime()
    }

    /// The song's length, as well as it's known, says `frame` is at its end, give or take what a listing may be off.
    private func isNearEnd(_ frame: Int64) -> Bool {
        let (exact, rate) = lock.withLock { (exactFrames, firstFormat?.sampleRate ?? 0) }
        guard rate > 0 else { return false }
        let seconds = exact.map { Double($0) / Double(rate) } ?? bytes.serverDuration ?? listedDuration ?? 0
        return seconds > 0 && seconds - Double(frame) / Double(rate) <= max(5, seconds * 0.02)
    }

    /// The stream asked for from `frame`'s second had nothing, and that's the song's end (a seek to its very end, N123).
    /// Anywhere else an empty answer is the server's fault, and the song fails (N127). The next read starts over.
    func isPastEnd(_ error: any Error, at frame: Int64) -> Bool {
        guard PlayTrouble(error).isUnplayable, bytes.isSequentialStream, let length = bytes.totalLength,
              length < Self.emptyLength else { return false }
        lock.withLock {
            opening = nil
            nextStart = 0
        }
        bytes.restart(at: bytes.url, fetches: false)
        return isNearEnd(frame)
    }

    // MARK: The streams

    /// The stream now in `bytes`, open.
    func currentPart() async throws -> Part {
        let task = lock.withLock { () -> Task<Part, any Error> in
            if let opening { return opening }
            let start = nextStart
            let task = Task<Part, any Error> { try await self.openPart(startFrame: start) }
            opening = task
            return task
        }
        do {
            return try await task.value
        } catch {
            lock.withLock { if opening == task { opening = nil } }
            throw error
        }
    }

    /// The store starts over on the stream from `frame`'s second (from the start for 0).
    func restart(at frame: Int64, sampleRate: Int) {
        let seconds = sampleRate > 0 ? max(0, frame) / Int64(sampleRate) : 0
        let length = bytes.isSequentialStream ? nil : bytes.totalLength
        lock.withLock {
            if nextStart == 0 { wholeLength = length }
            opening = nil
            nextStart = seconds * Int64(sampleRate)
        }
        bytes.restart(at: Self.address(bytes.url, seconds: seconds))
    }

    /// `url` asking for the stream from `seconds` on (`timeOffset`); `url` itself for 0.
    static func address(_ url: URL, seconds: Int64) -> URL {
        guard seconds > 0, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var items = (components.percentEncodedQueryItems ?? []).filter { $0.name != "timeOffset" }
        items.append(URLQueryItem(name: "timeOffset", value: String(seconds)))
        components.percentEncodedQueryItems = items
        return components.url ?? url
    }

    private func openPart(startFrame: Int64) async throws -> Part {
        var tries = 0
        var startFrame = startFrame
        while true {
            do {
                if startFrame > 0 {
                    _ = try await bytes.read(at: 0, count: 1)
                    let length = bytes.isSequentialStream ? nil : bytes.totalLength
                    lock.withLock {
                        // The very same length again: the whole original, not the song from that second (N123).
                        guard let length, length == wholeLength else { return }
                        isOriginal = true
                        nextStart = 0
                        startFrame = 0
                    }
                }
                let inner = try await sniff()
                let format = try await inner.open()
                if let first = lock.withLock({ firstFormat }) {
                    guard first.sampleRate == format.sampleRate, first.channels == format.channels else {
                        throw ToolboxSong.unplayable("the stream changed its format")
                    }
                } else {
                    lock.withLock { firstFormat = format }
                }
                return Part(startFrame: startFrame, inner: inner, format: format)
            } catch is SongBytes.BrokenOff {
                // Broken off before it could be opened: asked again from the same place.
                tries += 1
                guard tries < Self.openTries else { throw SongBytes.Trouble.network("The stream broke off") }
                let rate = lock.withLock { firstFormat?.sampleRate } ?? 0
                bytes.restart(at: Self.address(bytes.url, seconds: rate > 0 ? startFrame / Int64(rate) : 0))
            }
        }
    }

    /// The decoder for the stream's first bytes.
    private func sniff() async throws -> any SongDecoder {
        let head = try await bytes.readFully(at: 0, count: 12)
        if head.count >= 4, head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53 { return OggOpusSong(bytes: bytes) }
        var container = AudioContainer.sniff(head)
        let tags = AudioContainer.tagLength(head)
        if container == nil, tags > 0, tags < AudioContainer.tagLimit {
            container = AudioContainer.sniff(try await bytes.readFully(at: tags, count: 12))
        }
        // The original file (it has a length, a transcode in the making none) starting with damage: by its name, as
        // `PickedSong` (N97).
        if container == nil, !bytes.isSequentialStream { container = named }
        switch container {
        case .flac: return FLACSong(bytes: bytes)
        case let other?: return ToolboxSong(bytes: bytes, container: other, waitsForExactPlace: !lock.withLock { isOriginal })
        case nil: throw ToolboxSong.unplayable("a transcode this engine doesn't play")
        }
    }
}

/// Reads one `TranscodedSong` from a place on, through the stream that holds it (N94). One run's own.
final class TranscodedReader: SongReader {
    let song: TranscodedSong
    private var part: TranscodedSong.Part
    private var inner: any SongReader
    /// The song frame of the next sample given.
    private var nextFrame: Int64 = 0
    private var hasRead = false
    /// Where the stream last ended too soon and was asked again (N123).
    private var askedAgainAt: Int64?
    /// Nothing of the song is left where the seek went.
    private var isPastEnd = false
    /// The song was read up to the end that was asked again.
    private var hasReadToEnd = false

    init(song: TranscodedSong, part: TranscodedSong.Part, inner: any SongReader) {
        self.song = song
        self.part = part
        self.inner = inner
    }

    var format: SongFormat { song.format(of: part) }

    func seek(to frame: Int64) async throws {
        let frame = max(0, frame)
        isPastEnd = false
        askedAgainAt = nil
        hasReadToEnd = false
        var current = try await song.currentPart()
        var asksAgain = frame < current.startFrame
        if !asksAgain, frame > current.startFrame, let places = current.inner as? any SongPlaces,
           try await !places.isHere(frame: frame - current.startFrame), await song.seeksPartsByTime() {
            // Not here yet: the server sends it from that second rather than the whole way there.
            asksAgain = true
        }
        if asksAgain {
            // A seek called off meanwhile must not move the stream under the one after it (`SongOpening.grace`).
            try Task.checkCancellation()
            song.restart(at: frame, sampleRate: current.format.sampleRate)
            do {
                current = try await song.currentPart()
            } catch where song.isPastEnd(error, at: frame) {
                isPastEnd = true
                return
            }
        }
        try await use(current, at: frame)
    }

    /// Reads `part` from song frame `frame`.
    private func use(_ part: TranscodedSong.Part, at frame: Int64) async throws {
        self.part = part
        inner = try await part.inner.makeReader()
        try await inner.seek(to: max(0, frame - part.startFrame))
        nextFrame = frame
        hasRead = false
    }

    /// The stream ended where the song shouldn't have: asked again from there (a second before, so that a true end
    /// still brings something), or from its start where the server takes no time. False when that's its end after all: it
    /// got no further than the last time, or the server has nothing more (N123).
    private func goesOnPastEnd() async throws -> Bool {
        let rate = Int64(part.format.sampleRate)
        guard song.bytes.isSequentialStream, song.endsShort(at: nextFrame),
              askedAgainAt.map({ nextFrame >= $0 + 2 * rate }) ?? true else { return false }
        askedAgainAt = nextFrame
        PlaybackLog.log.notice("own engine: a transcoded stream ended early, at \(self.nextFrame / max(1, rate), privacy: .public) s; asked again")
        let byTime = await song.seeksPartsByTime()
        song.restart(at: byTime ? max(0, nextFrame - rate) : 0, sampleRate: Int(rate))
        do {
            try await use(try await song.currentPart(), at: nextFrame)
            return true
        } catch where song.isPastEnd(error, at: nextFrame) {
            return false
        }
    }

    /// The stream's next piece, asked again where it ended too soon; nil at the song's end.
    private func nextPiece() async throws -> PCMPiece? {
        while true {
            if let piece = try await inner.read() { return piece }
            let wasRead = hasRead
            guard try await goesOnPastEnd() else {
                // Nothing more came: the end read before is the song's.
                if hasReadToEnd { hasRead = true }
                return nil
            }
            hasReadToEnd = wasRead
        }
    }

    func read() async throws -> PCMPiece? {
        if isPastEnd { return nil }
        var breaks = 0
        while true {
            do {
                guard var piece = try await nextPiece() else {
                    // Read to the end: now the song's length is exact.
                    if hasRead { song.noteEnd(at: nextFrame) }
                    // N124: nothing at all from its first frame is a failure, not an end.
                    if !hasRead, nextFrame == 0, part.startFrame == 0 { throw ToolboxSong.noAudio }
                    return nil
                }
                piece.frame += part.startFrame
                nextFrame = piece.frame + Int64(piece.count)
                hasRead = true
                return piece
            } catch is SongBytes.BrokenOff {
                // The connection broke off: the rest from where the song stands (`timeOffset`), exactly.
                breaks += 1
                guard breaks <= TranscodedSong.openTries else { throw SongBytes.Trouble.network("The stream broke off") }
                PlaybackLog.log.notice("own engine: a transcoded stream broke off; asked again from \(self.nextFrame / Int64(max(1, self.part.format.sampleRate)), privacy: .public) s")
                song.restart(at: nextFrame, sampleRate: part.format.sampleRate)
                try await use(try await song.currentPart(), at: nextFrame)
            }
        }
    }
}

/// Which servers take `timeOffset` on a transcoded stream (OpenSubsonic's `transcodeOffset`, N94), by address:
/// asked when the player connects to a server (`note`), read by a transcoded song when it seeks or breaks off.
final class TranscodeOffsets: @unchecked Sendable {
    static let shared = TranscodeOffsets()

    private let lock = NSLock()
    private var checks: [String: Task<Bool?, Never>] = [:]
    /// The most a seek waits for the server's answer when it isn't in yet.
    static let wait: Duration = .seconds(2)

    /// Asks `client`'s server once (SubsonicKit keeps the answer); a failed ask is forgotten, for the next connect.
    func note(_ client: SubsonicClient) {
        let key = Self.key(client.baseURL)
        lock.withLock {
            guard checks[key] == nil else { return }
            checks[key] = Task { [weak self] in
                let answer = try? await client.supportsTranscodeOffset()
                if answer == nil { self?.forget(key) }
                return answer
            }
        }
    }

    /// Tests: `url`'s server takes `timeOffset` or not.
    func set(_ supports: Bool, for base: URL) {
        lock.withLock { checks[Self.key(base)] = Task { supports } }
    }

    private func forget(_ key: String) {
        lock.withLock { checks[key] = nil }
    }

    func supports(_ url: URL) async -> Bool {
        let address = url.absoluteString
        guard let task = lock.withLock({ checks.first { address.hasPrefix($0.key + "/rest/") }?.value }) else { return false }
        let answer = await withTaskGroup(of: Bool?.self) { group -> Bool? in
            group.addTask { await task.value ?? false }
            group.addTask {
                try? await Task.sleep(for: Self.wait)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return answer ?? false
    }

    static func key(_ base: URL) -> String {
        var text = base.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

/// D373 (N94): a song in a format no Apple decoder plays (Vorbis, WMA, APE, WavPack, DSD, …, or anything the own
/// engine gives back) is asked from the server as a transcode instead of untouched: in the format the user chose
/// for transcoding (MP3 when that's "Original" or transcoding is off), at 320 kbps, since an untouched stream means
/// the user's quality there is the original.
enum TranscodeFallback {
    static let bitRate = 320

    /// Suffixes (and MIME types) of formats no Apple decoder plays.
    static let undecodableSuffixes: Set<String> = [
        "ogg", "oga", "opus", "spx", "wma", "asf", "ape", "wv", "dsf", "dff", "mpc", "tta", "tak", "shn", "mka",
        "webm", "ra", "rm",
    ]
    static let undecodableTypes: Set<String> = [
        "audio/ogg", "audio/x-ogg", "application/ogg", "audio/opus", "audio/vorbis", "audio/x-ms-wma", "audio/ape",
        "audio/x-ape", "audio/x-monkeys-audio", "audio/wavpack", "audio/x-wavpack", "audio/dsd", "audio/x-dsf",
        "audio/x-dff", "audio/x-musepack", "audio/webm", "audio/x-matroska", "audio/x-tta", "audio/x-realaudio",
    ]

    /// The listing names a format no Apple decoder plays (by its suffix, else its MIME type).
    static func isUndecodable(suffix: String?, contentType: String?) -> Bool {
        if let suffix = suffix?.lowercased().trimmingCharacters(in: .whitespaces), !suffix.isEmpty {
            return undecodableSuffixes.contains(suffix)
        }
        let type = contentType.map { String($0.split(separator: ";", maxSplits: 1).first ?? "").lowercased().trimmingCharacters(in: .whitespaces) }
        return type.map(undecodableTypes.contains) ?? false
    }

    /// The format asked for: the user's, else MP3.
    static func format(defaults: UserDefaults) -> String {
        let settings = TranscodingSettings(defaults: defaults)
        return settings.isEnabled && settings.format != "raw" ? settings.format : "mp3"
    }

    /// `source`'s song asked for as a transcode; nil for a file, or when a real conversion was asked for already.
    ///
    /// - An untouched stream: at 320 kbps.
    /// - A stream with a bit rate limit (the user's quality): at the same limit. Navidrome (0.64.2,
    ///   `buildLegacyClientInfo`) sends the **original** for one when no format is named and the song isn't listed above
    ///   the limit (a rate it doesn't know counts as 0), or when the format named is the file's own suffix and it's
    ///   within the limit. Another format than the file's own is always converted.
    ///
    /// - Parameter converts: the original can't play, so the format is never its own suffix (an MP3 is asked as AAC).
    ///   False for a song only listed in a format Apple doesn't decode: an Opus file asked as Opus may come as it is,
    ///   which the engine reads.
    static func source(
        for source: SongSource, listedDuration: TimeInterval? = nil, converts: Bool = true, defaults: UserDefaults
    ) -> SongSource? {
        guard !source.url.isFileURL, var components = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { return nil }
        let suffix: String?
        var limit = String(bitRate)
        var length = listedDuration
        switch source.kind {
        case .file: return nil
        case .untouched(let listed, _): suffix = (listed ?? source.originalSuffix)?.lowercased()
        case .transcoded(let asked, let known):
            suffix = source.originalSuffix?.lowercased()
            // Converted already: asked again it would only be the same. So this never goes round.
            if let asked, asked.lowercased() != suffix { return nil }
            if let rate = components.queryItems?.first(where: { $0.name == "maxBitRate" })?.value { limit = rate }
            length = length ?? known
        }
        var format = format(defaults: defaults)
        if converts, format == suffix { format = suffix == "mp3" ? "aac" : "mp3" }
        var items = (components.percentEncodedQueryItems ?? []).filter { !["maxBitRate", "format", "timeOffset"].contains($0.name) }
        items.append(URLQueryItem(name: "maxBitRate", value: limit))
        items.append(URLQueryItem(name: "format", value: format))
        components.percentEncodedQueryItems = items
        guard let url = components.url else { return nil }
        return SongSource(
            url: url, kind: .transcoded(format: format, listedDuration: length), gain: source.gain, originalSuffix: suffix
        )
    }
}
