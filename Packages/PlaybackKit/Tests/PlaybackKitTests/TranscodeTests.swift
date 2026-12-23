import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N94: transcoded streams on the own engine. The fixtures are real transcodes made by a Navidrome server's own
/// `ffmpeg` (7.1.6) with Navidrome's default commands at 128 kbps, of a generated sweep (no music): 4 s from the
/// start, and the same from 2 s (`-ss 2`, what `timeOffset=2` asks for). Left channel 0.3·sin(2π(220 + 300t)t), right
/// 0.3·sin(2π(330 + 200t)t), made at 44.1 kHz (`docs/log/N94.md`).
enum TranscodeFixtures {
    static func url(_ format: String, from seconds: Int) throws -> URL {
        try #require(Bundle.module.url(forResource: "transcode-sweep-from-\(seconds)", withExtension: format, subdirectory: "Fixtures"))
    }

    static func data(_ format: String, from seconds: Int) throws -> Data {
        try Data(contentsOf: url(format, from: seconds))
    }

    /// The sweep itself at `rate`, stereo interleaved.
    static func sweep(frames: Int, rate: Double) -> [Float] {
        var out = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let t = Double(frame) / rate
            out[frame * 2] = Float(0.3 * sin(2 * .pi * (220 + 300 * t) * t))
            out[frame * 2 + 1] = Float(0.3 * sin(2 * .pi * (330 + 200 * t) * t))
        }
        return out
    }

    /// The shift (in frames) at which `signal`'s frames `from..<from + count` best match `reference`: signal frame
    /// `i` holds reference frame `i - lag`.
    static func lag(_ signal: [Float], _ reference: [Float], from: Int, count: Int, within: ClosedRange<Int>) -> Int {
        let signalFrames = signal.count / 2, referenceFrames = reference.count / 2
        var best = 0
        var bestScore = -Double.infinity
        for lag in within {
            var dot = 0.0, a2 = 0.0, b2 = 0.0
            for frame in from..<min(from + count, signalFrames) {
                let other = frame - lag
                guard other >= 0, other < referenceFrames else { continue }
                for channel in 0..<2 {
                    let a = Double(signal[frame * 2 + channel]), b = Double(reference[other * 2 + channel])
                    dot += a * b
                    a2 += a * a
                    b2 += b * b
                }
            }
            let score = a2 > 0 && b2 > 0 ? dot / (a2 * b2).squareRoot() : -1
            if score > bestScore {
                bestScore = score
                best = lag
            }
        }
        return best
    }

    /// Every piece `reader` gives from where it stands, checked to follow each other without a gap.
    static func readAll(_ reader: any SongReader) async throws -> (first: Int64, samples: [Float]) {
        var first: Int64?
        var next: Int64 = 0
        var samples: [Float] = []
        while let piece = try await reader.read() {
            if first == nil { first = piece.frame } else { #expect(piece.frame == next) }
            next = piece.frame + Int64(piece.count)
            samples += piece.samples
        }
        return (first ?? 0, samples)
    }

    /// The largest difference between `a` and `b` over their common frames.
    static func largestDifference(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> Float {
        zip(a, b).reduce(Float(0)) { max($0, abs($1.0 - $1.1)) }
    }
}

/// A server that transcodes (N94): every answer a 200 with no length and no ranges, in chunks, from the stream asked
/// for by `timeOffset` (`streams[seconds]`).
final class TranscodeServer: FeedConnections, @unchecked Sendable {
    private final class Sending: FeedTask {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    let queue: DispatchQueue
    let streams: [Int: Data]
    private(set) var generation = 0
    /// Every request's address.
    private(set) var addresses: [URL] = []
    /// The next requests each break off, as a lost connection, after this many bytes.
    var cuts: [Int] = []
    var chunk = 4096
    var chunkDelay: TimeInterval = 0
    var duration: String? = "4.0"
    private var waiters: [@Sendable () -> Void] = []

    init(queue: DispatchQueue, streams: [Int: Data]) {
        self.queue = queue
        self.streams = streams
    }

    var offsets: [Int] {
        queue.sync {
            addresses.map { url in
                (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "timeOffset" }?.value)
                    .flatMap(Int.init) ?? 0
            }
        }
    }

    func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
        let sending = Sending()
        guard let url = request.url else { return sending }
        addresses.append(url)
        let seconds = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "timeOffset" }?.value)
            .flatMap(Int.init) ?? 0
        queue.async { [self] in
            guard let blob = streams[seconds] else {
                handler.finished(URLError(.badServerResponse))
                return
            }
            var headers = ["Content-Type": "audio/mpeg", "Accept-Ranges": "none"]
            if let duration { headers["X-Content-Duration"] = duration }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers),
                  handler.received(response) == .allow else {
                handler.finished(URLError(.cancelled))
                return
            }
            var end = blob.count
            var isCut = false
            if !cuts.isEmpty {
                end = min(end, cuts.removeFirst())
                isCut = true
            }
            deliver(blob, from: 0, to: end, isCut: isCut, sending: sending, handler: handler)
        }
        return sending
    }

    private func deliver(_ blob: Data, from offset: Int, to end: Int, isCut: Bool, sending: Sending, handler: any FeedTaskHandler) {
        guard !sending.isCancelled else {
            handler.finished(URLError(.cancelled))
            return
        }
        guard offset < end else {
            handler.finished(isCut ? URLError(.networkConnectionLost) : nil)
            return
        }
        let upper = min(end, offset + chunk)
        handler.received(blob.subdata(in: offset..<upper))
        queue.asyncAfter(deadline: .now() + chunkDelay) { [self] in
            deliver(blob, from: upper, to: end, isCut: isCut, sending: sending, handler: handler)
        }
    }

    func renew(ifStill generation: Int) {
        if generation == self.generation { networkChanged() }
    }

    func whenRenewed(_ action: @escaping @Sendable () -> Void) {
        waiters.append(action)
    }

    func networkChanged() {
        generation += 1
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter() }
    }
}

@Suite struct SequentialBytesTests {
    let queue = DispatchQueue(label: "test.sequential-bytes")
    let address = URL(string: "https://music.example/rest/stream?id=1&maxBitRate=128&format=mp3")!

    private func makeBytes(_ server: TranscodeServer, sequential: Bool = true) -> SongBytes {
        let bytes = SongBytes(
            url: address, connections: server, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: nil
        )
        bytes.allowsSequential = sequential
        return bytes
    }

    @Test func aStreamWithNoLengthIsReadAsItArrivesAndEndsWithItsLength() async throws {
        let blob = try TranscodeFixtures.data("mp3", from: 0)
        let server = TranscodeServer(queue: queue, streams: [0: blob])
        server.chunkDelay = 0.005
        let bytes = makeBytes(server)
        _ = try await bytes.read(at: 0, count: 10)
        #expect(bytes.isSequentialStream)
        #expect(bytes.totalLength == nil)
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count + 100)) == blob)
        #expect(bytes.totalLength == Int64(blob.count))
        #expect(bytes.isHere(from: 0))
        #expect(try await bytes.read(at: Int64(blob.count), count: 10).isEmpty)
        #expect(bytes.serverDuration == 4)
        #expect(server.offsets == [0])
        bytes.close()
    }

    @Test func notAskedForAsATranscodeItIsRefusedAsBefore() async throws {
        let server = TranscodeServer(queue: queue, streams: [0: try TranscodeFixtures.data("mp3", from: 0)])
        let bytes = makeBytes(server, sequential: false)
        await #expect(throws: SongBytes.Trouble.wholeOnly) { try await bytes.read(at: 0, count: 10) }
        bytes.close()
    }

    @Test func aBrokenStreamIsAskedAgainFromItsStart() async throws {
        let blob = try TranscodeFixtures.data("opus", from: 0)
        let server = TranscodeServer(queue: queue, streams: [0: blob])
        server.cuts = [20_000]
        let bytes = makeBytes(server)
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(server.offsets == [0, 0])
        bytes.close()
    }

    @Test func withTimeOffsetsABrokenStreamIsLeftToItsReaderAndStartsOver() async throws {
        let blob = try TranscodeFixtures.data("opus", from: 0)
        let later = try TranscodeFixtures.data("opus", from: 2)
        let server = TranscodeServer(queue: queue, streams: [0: blob, 2: later])
        server.cuts = [20_000]
        let bytes = makeBytes(server)
        bytes.restartsOnDrop = true
        await #expect(throws: SongBytes.BrokenOff.self) { try await bytes.readFully(at: 0, count: 30_000) }
        // What came is still read.
        #expect(Data(try await bytes.readFully(at: 100, count: 1000)) == blob.subdata(in: 100..<1100))
        bytes.restart(at: TranscodedSong.address(address, seconds: 2))
        #expect(Data(try await bytes.readFully(at: 0, count: later.count)) == later)
        #expect(bytes.totalLength == Int64(later.count))
        #expect(server.offsets == [0, 2])
        bytes.close()
    }
}

@Suite struct OggOpusTests {
    let queue = DispatchQueue(label: "test.ogg-opus")

    /// The file's last page's granule position, read straight from its bytes.
    private func lastGranule(_ data: Data) -> Int64 {
        let bytes = Array(data)
        var at = 0, granule: Int64 = -1
        while at + 27 <= bytes.count, let fixed = OggPage.fixedHeader(Array(bytes[at..<at + 27])) {
            let lacing = bytes[(at + 27)..<(at + 27 + fixed.segments)]
            if fixed.granule >= 0 { granule = fixed.granule }
            at += 27 + fixed.segments + lacing.reduce(0) { $0 + Int($1) }
        }
        return granule
    }

    @Test func packetsAreCutFromTheLacing() {
        let page = OggPage(offset: 0, lacing: [255, 10, 3, 255, 255], granule: 960, flags: 0, serial: 1)
        let layout = page.packetRanges
        #expect(layout.ranges == [0..<265, 265..<268, 268..<778])
        #expect(layout.isOpenAtEnd)
        #expect(page.bodyLength == 778)
    }

    @Test func aPacketsLengthComesFromItsFirstByte() {
        // CELT 20 ms, one frame; SILK 60 ms, two frames; code 3 with 3 CELT 2.5 ms frames.
        #expect(OpusPacket.samples([31 << 3]) == 960)
        #expect(OpusPacket.samples([(3 << 3) | 1]) == 5760)
        #expect(OpusPacket.samples([(16 << 3) | 3, 3]) == 360)
    }

    @Test func theServersOpusDecodesWithItsPreSkipDroppedAndItsEndCut() async throws {
        let url = try TranscodeFixtures.url("opus", from: 0)
        let song = OggOpusSong(bytes: SongBytes(url: url, heads: nil))
        let info = try await song.info()
        #expect(info.channels == 2 && info.preSkip == 312 && info.gain == 1 && info.firstSample == 0)
        let decoded = try await TranscodeFixtures.readAll(try await song.makeReader())
        #expect(decoded.first == 0)
        // Exactly what the last page's granule says, less the pre-skip: 4 s at 48 kHz.
        #expect(Int64(decoded.samples.count / 2) == lastGranule(try TranscodeFixtures.data("opus", from: 0)) - 312)
        #expect(decoded.samples.count / 2 == 192_000)
        // The first sample is the sweep's first: nothing of the encoder's look-ahead is left.
        let sweep = TranscodeFixtures.sweep(frames: 192_000, rate: 48000)
        #expect(TranscodeFixtures.lag(decoded.samples, sweep, from: 24000, count: 4800, within: -400...400) == 0)
    }

    @Test(arguments: [0.4, 1.7, 3.2])
    func aSeekLandsExactly(seconds: Double) async throws {
        let url = try TranscodeFixtures.url("opus", from: 0)
        let song = OggOpusSong(bytes: SongBytes(url: url, heads: nil))
        let whole = try await TranscodeFixtures.readAll(try await song.makeReader()).samples
        let reader = try await song.makeReader()
        let target = Int64(seconds * 48000)
        try await reader.seek(to: target)
        let part = try await TranscodeFixtures.readAll(reader)
        #expect(part.first == target)
        #expect(part.samples.count == whole.count - Int(target) * 2)
        // From a page 80 ms before, the decoder's state has settled to what playing through gives.
        let difference = TranscodeFixtures.largestDifference(part.samples[0..<9600], whole[Int(target) * 2..<Int(target) * 2 + 9600])
        #expect(difference < 0.01)
    }
}

@Suite(.serialized) struct TranscodedSongTests {
    let queue = DispatchQueue(label: "test.transcoded")
    let address = URL(string: "https://music.example/rest/stream?id=1&maxBitRate=128&format=mp3")!

    static func rate(_ format: String) -> Int { format == "opus" ? 48000 : 44100 }

    private func makeSong(_ server: TranscodeServer, listed: TimeInterval? = 5, seeksByTime: Bool) -> TranscodedSong {
        let bytes = SongBytes(
            url: address, connections: server, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: nil
        )
        return TranscodedSong(bytes: bytes, listedDuration: listed) { _ in seeksByTime }
    }

    /// The whole transcode from its start, as the engine reads it.
    private func whole(_ format: String) async throws -> [Float] {
        let server = TranscodeServer(queue: queue, streams: [0: try TranscodeFixtures.data(format, from: 0)])
        let song = makeSong(server, seeksByTime: false)
        defer { song.bytes.close() }
        return try await TranscodeFixtures.readAll(try await song.makeReader()).samples
    }

    @Test(arguments: ["mp3", "opus", "aac"])
    func itPlaysAsItArrivesWithTheListedLengthThenTheExactOne(format: String) async throws {
        let server = TranscodeServer(queue: queue, streams: [0: try TranscodeFixtures.data(format, from: 0)])
        server.duration = nil
        server.chunkDelay = 0.002
        let song = makeSong(server, seeksByTime: false)
        defer { song.bytes.close() }
        let rate = Self.rate(format)
        let opened = try await song.open()
        #expect(opened.sampleRate == rate && opened.channels == 2)
        #expect(opened.frameCount == Int64(5 * rate))
        #expect(song.settledDuration == nil)
        let reader = try await song.makeReader()
        let decoded = try await TranscodeFixtures.readAll(reader)
        let frames = decoded.samples.count / 2
        #expect(decoded.first == 0)
        #expect(song.settledDuration == Double(frames) / Double(rate))
        #expect(reader.format.frameCount == Int64(frames))
        #expect(try await song.open().frameCount == Int64(frames))
        // Opus is exact from the first sample; MP3 and AAC keep their encoder's delay (the same in every stream).
        let lag = TranscodeFixtures.lag(decoded.samples, TranscodeFixtures.sweep(frames: frames, rate: Double(rate)),
                                        from: rate / 2, count: 4096, within: -200...2600)
        print("TranscodedSongTests: \(format) \(frames) frames, the sweep \(lag) frames in")
        if format == "opus" { #expect(lag == 0) } else { #expect((500...2600).contains(lag)) }
        #expect(server.offsets == [0])
    }

    @Test(arguments: ["mp3", "opus", "aac"])
    func aFarSeekAsksFromThatSecondAndLandsExactly(format: String) async throws {
        let reference = try await whole(format)
        let server = TranscodeServer(
            queue: queue, streams: [0: try TranscodeFixtures.data(format, from: 0), 2: try TranscodeFixtures.data(format, from: 2)]
        )
        server.chunk = 1024
        server.chunkDelay = 0.05
        let song = makeSong(server, seeksByTime: true)
        defer { song.bytes.close() }
        let rate = Self.rate(format)
        _ = try await song.open()
        let reader = try await song.makeReader()
        let target = Int64(rate * 5 / 2)
        try await reader.seek(to: target)
        let piece = try #require(try await reader.read())
        #expect(piece.frame == target)
        #expect(server.offsets == [0, 2])
        // The same sound as the stream from the start at that place: two encodes, so alike, not equal.
        var samples = piece.samples
        while samples.count < 8192 * 2, let more = try await reader.read() { samples += more.samples }
        let lag = TranscodeFixtures.lag(
            [Float](repeating: 0, count: Int(target) * 2) + samples, reference, from: Int(target), count: 4096, within: -40...40
        )
        #expect(lag == 0)
    }

    @Test(arguments: ["mp3", "opus", "aac"])
    func aSeekWithinWhatsHereAsksNothingAndIsExact(format: String) async throws {
        let reference = try await whole(format)
        let server = TranscodeServer(queue: queue, streams: [0: try TranscodeFixtures.data(format, from: 0)])
        let song = makeSong(server, seeksByTime: true)
        defer { song.bytes.close() }
        _ = try await TranscodeFixtures.readAll(try await song.makeReader())
        let rate = Self.rate(format)
        let target = Int64(rate * 13 / 10)
        let reader = try await song.makeReader()
        try await reader.seek(to: target)
        let part = try await TranscodeFixtures.readAll(reader)
        #expect(part.first == target)
        #expect(server.offsets == [0])
        let start = Int(target) * 2
        #expect(part.samples.count == reference.count - start)
        let difference = TranscodeFixtures.largestDifference(part.samples[0..<8192], reference[start..<start + 8192])
        #expect(difference < 0.01)
    }

    @Test(arguments: ["mp3", "opus", "aac"])
    func withoutTimeOffsetAFarSeekWaitsForTheBytes(format: String) async throws {
        let reference = try await whole(format)
        let server = TranscodeServer(queue: queue, streams: [0: try TranscodeFixtures.data(format, from: 0)])
        server.chunk = 2048
        server.chunkDelay = 0.01
        let song = makeSong(server, seeksByTime: false)
        defer { song.bytes.close() }
        let rate = Self.rate(format)
        _ = try await song.open()
        let reader = try await song.makeReader()
        let target = Int64(rate * 3)
        try await reader.seek(to: target)
        let part = try await TranscodeFixtures.readAll(reader)
        #expect(part.first == target)
        #expect(server.offsets == [0])
        let start = Int(target) * 2
        let difference = TranscodeFixtures.largestDifference(part.samples[0..<4096], reference[start..<start + 4096])
        #expect(difference < 0.01)
    }

    /// The connection breaks off 2.6 s into the stream: the rest comes from `timeOffset=2`, and the song plays on
    /// from the exact frame it stood at.
    @Test(arguments: ["mp3", "opus"])
    func aDropIsAskedAgainFromWhereTheSongStands(format: String) async throws {
        let first = try TranscodeFixtures.data(format, from: 0)
        let later = try TranscodeFixtures.data(format, from: 2)
        let server = TranscodeServer(queue: queue, streams: [0: first, 2: later])
        server.cuts = [cut(format, first)]
        let song = makeSong(server, seeksByTime: true)
        defer { song.bytes.close() }
        _ = try await song.open()
        try await Task.sleep(for: .milliseconds(50))
        #expect(song.bytes.restartsOnDrop)
        let decoded = try await TranscodeFixtures.readAll(try await song.makeReader())
        #expect(server.offsets == [0, 2])
        let rate = Self.rate(format)
        // To the end of the stream from 2 s.
        let laterFrames = try await {
            let server = TranscodeServer(queue: queue, streams: [0: later])
            let song = makeSong(server, seeksByTime: false)
            defer { song.bytes.close() }
            return try await TranscodeFixtures.readAll(try await song.makeReader()).samples.count / 2
        }()
        #expect(decoded.samples.count / 2 == 2 * rate + laterFrames)
        let lag = TranscodeFixtures.lag(decoded.samples, try await whole(format), from: Int(Double(rate) * 2.8), count: 4096, within: -40...40)
        #expect(lag == 0)
    }

    /// Where 2.6 s of the stream ends: for Opus, in the middle of the page after the first one past 2 s.
    private func cut(_ format: String, _ data: Data) -> Int {
        guard format == "opus" else { return Int(2.6 * 16000) }
        let bytes = Array(data)
        var at = 0
        while at + 27 <= bytes.count, let fixed = OggPage.fixedHeader(Array(bytes[at..<at + 27])) {
            let length = 27 + fixed.segments + bytes[(at + 27)..<(at + 27 + fixed.segments)].reduce(0) { $0 + Int($1) }
            if fixed.granule - 312 >= 96000 { return at + length + 100 }
            at += length
        }
        return data.count / 2
    }

    @Test func theAddressAsksFromASecond() throws {
        let url = URL(string: "https://music.example/rest/stream?u=a%2Bb&t=x&s=y&id=1&timeOffset=9")!
        let moved = TranscodedSong.address(url, seconds: 42)
        #expect(moved.absoluteString == "https://music.example/rest/stream?u=a%2Bb&t=x&s=y&id=1&timeOffset=42")
        #expect(TranscodedSong.address(url, seconds: 0) == url)
    }
}

/// D373 (N94): formats no Apple decoder plays are asked from the server as transcodes.
@MainActor
@Suite struct TranscodeFallbackTests {
    private let ogg = SongSource(
        url: URL(string: "https://music.example/rest/stream?u=a%2Bb&t=x&s=y&id=ogg&format=raw")!, kind: .untouched(suffix: "ogg", contentType: "audio/ogg")
    )

    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "n94.\(UUID().uuidString)")!
    }

    @Test func theFormatsNoAppleDecoderPlays() {
        for suffix in ["ogg", "OGG", "opus", "wma", "ape", "wv", "dsf", "dff"] {
            #expect(TranscodeFallback.isUndecodable(suffix: suffix, contentType: nil))
        }
        for suffix in ["mp3", "flac", "m4a", "wav", "aiff", "aac"] {
            #expect(!TranscodeFallback.isUndecodable(suffix: suffix, contentType: nil))
        }
        #expect(TranscodeFallback.isUndecodable(suffix: nil, contentType: "audio/ogg; codecs=vorbis"))
        #expect(!TranscodeFallback.isUndecodable(suffix: nil, contentType: nil))
    }

    @Test func itIsAskedAsMP3At320OrInTheUsersFormat() throws {
        let settings = defaults()
        let source = try #require(TranscodeFallback.source(for: ogg, listedDuration: 200, defaults: settings))
        #expect(source.url.absoluteString == "https://music.example/rest/stream?u=a%2Bb&t=x&s=y&id=ogg&maxBitRate=320&format=mp3")
        #expect(source.kind == .transcoded(format: "mp3", listedDuration: 200))
        settings.set(true, forKey: TranscodingSettings.enabledKey)
        settings.set("opus", forKey: TranscodingSettings.formatKey)
        #expect(TranscodeFallback.source(for: ogg, defaults: settings)?.url.query()?.hasSuffix("maxBitRate=320&format=opus") == true)
        // Never for a file or a transcode already.
        #expect(TranscodeFallback.source(for: source, defaults: settings) == nil)
        #expect(TranscodeFallback.source(for: SongSource(url: URL(filePath: "/tmp/a.ogg"), kind: .file), defaults: settings) == nil)
    }

    @Test func thePlayerAsksForAnOggSongAsATranscode() throws {
        let rig = try Rig()
        var song = song("o")
        song.suffix = "ogg"
        rig.player.playSong(song, playlist: [song])
        let source = try #require(rig.engine.loadedSources.last)
        #expect(source.kind == .transcoded(format: "mp3", listedDuration: 200))
        let items = URLComponents(url: source.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "format", value: "mp3")))
        #expect(items.contains(URLQueryItem(name: "maxBitRate", value: "320")))
    }
}
