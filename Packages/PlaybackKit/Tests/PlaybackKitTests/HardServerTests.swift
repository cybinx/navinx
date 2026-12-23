import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// A server that answers each request as the test says (N123): the servers and proxies that break the rules.
final class HardServer: FeedConnections, @unchecked Sendable {
    struct Ask {
        var index: Int
        var offset: Int
        var timeOffset: Int
        var headers: [String: String]
    }
    struct Answer {
        var status = 206
        var headers: [String: String] = [:]
        var body = Data()
        /// The connection is lost after the body (else a clean end).
        var isLost = false
        /// Never reached at all.
        var isRefused = false
        var chunk = 64 * 1024
        var delay: TimeInterval = 0
    }
    private final class Sending: FeedTask {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    let queue: DispatchQueue
    private(set) var generation = 0
    private var all: [Ask] = []
    private var times: [Date] = []
    private let answer: (Ask) -> Answer
    /// Requests past this many get a 404, so a storm ends.
    static let most = 300

    init(queue: DispatchQueue, answer: @escaping (Ask) -> Answer) {
        self.queue = queue
        self.answer = answer
    }

    var asks: [Ask] { queue.sync { all } }
    var starts: [Int] { asks.map(\.offset) }
    /// Seconds between one request and the next.
    var gaps: [TimeInterval] { queue.sync { zip(times.dropFirst(), times).map { $0.timeIntervalSince($1) } } }

    static func ranged(_ blob: Data, _ ask: Ask) -> Answer {
        Answer(headers: ["Content-Range": "bytes \(ask.offset)-\(blob.count - 1)/\(blob.count)"], body: blob.subdata(in: ask.offset..<blob.count))
    }

    static func whole(_ blob: Data) -> Answer {
        Answer(status: 200, headers: ["Content-Length": "\(blob.count)"], body: blob)
    }

    /// In order with no length, as a transcode is made.
    static func transcode(_ blob: Data, seconds: String?) -> Answer {
        Answer(status: 200, headers: seconds.map { ["X-Content-Duration": $0] } ?? [:], body: blob, chunk: 4096)
    }

    func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
        let sending = Sending()
        let range = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst("bytes=".count).split(separator: "-")
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        let ask = Ask(
            index: all.count, offset: range.first.flatMap { Int($0) } ?? 0,
            timeOffset: items?.first { $0.name == "timeOffset" }?.value.flatMap(Int.init) ?? 0,
            headers: request.allHTTPHeaderFields ?? [:]
        )
        all.append(ask)
        times.append(Date())
        queue.async { [self] in
            let answer = ask.index < Self.most ? answer(ask) : Answer(status: 404)
            guard !answer.isRefused else {
                handler.finished(URLError(.cannotConnectToHost))
                return
            }
            let headers = ["Content-Type": "audio/mpeg"].merging(answer.headers) { $1 }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            guard handler.received(response) == .allow else {
                handler.finished(URLError(.cancelled))
                return
            }
            deliver(answer, from: 0, sending, handler)
        }
        return sending
    }

    private func deliver(_ answer: Answer, from at: Int, _ sending: Sending, _ handler: any FeedTaskHandler) {
        guard !sending.isCancelled else {
            handler.finished(URLError(.cancelled))
            return
        }
        guard at < answer.body.count else {
            handler.finished(answer.isLost ? URLError(.networkConnectionLost) : nil)
            return
        }
        let end = min(answer.body.count, at + answer.chunk)
        handler.received(answer.body.subdata(in: answer.body.startIndex + at..<answer.body.startIndex + end))
        queue.asyncAfter(deadline: .now() + answer.delay) { [self] in deliver(answer, from: end, sending, handler) }
    }

    func renew(ifStill generation: Int) {
        if generation == self.generation { self.generation += 1 }
    }

    func whenRenewed(_ action: @escaping @Sendable () -> Void) {}
}

/// N123: what a server or a proxy does wrong neither floods it nor stops the song.
@Suite(.serialized) struct HardServerTests {
    let queue = DispatchQueue(label: "test.hard-server")
    let address = URL(string: "https://music.example/rest/stream?id=hard&maxBitRate=128&format=mp3")!

    private func makeBytes(_ server: HardServer, window: TimeInterval = 5, wait: TimeInterval = 0.01) -> SongBytes {
        let bytes = SongBytes(
            url: address, connections: server, retry: FeedRetry(waits: [wait], window: window, timeout: 30), queue: queue, heads: nil
        )
        bytes.allowsSequential = true
        return bytes
    }

    private func makeSong(_ server: HardServer, listed: TimeInterval?, seeksByTime: Bool, window: TimeInterval = 5) -> TranscodedSong {
        TranscodedSong(bytes: makeBytes(server, window: window), listedDuration: listed) { _ in seeksByTime }
    }

    private func noise(_ count: Int) -> Data {
        var seed: UInt32 = 7
        return Data((0..<count).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(truncatingIfNeeded: seed >> 24)
        })
    }

    // MARK: Ranges ignored (10)

    @Test func aDropOnAServerIgnoringRangesTakesOneMoreRequest() async throws {
        let blob = noise(400_000)
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.whole(blob)
            if ask.index == 0 { answer.body = blob.prefix(200_000); answer.isLost = true }
            return answer
        }
        let bytes = makeBytes(server)
        defer { bytes.close() }
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(server.starts == [0, 200_000])
    }

    @Test(arguments: ["flac", "mp3", "m4a", "m4a, moov last"])
    func aFarSeekOnAServerIgnoringRangesLandsByReadingOn(kind: String) async throws {
        let url = switch kind {
        case "flac": try TestAudio.tone(seconds: 20, channels: 2)
        case "mp3": try ToolboxDecodingTests.mp3
        case "m4a": try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 20)
        default: try ToolboxDecodingTests.moovLast(try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 20)).url
        }
        let blob = try Data(contentsOf: url)
        let reference = try TestAudio.reference(url)
        let server = HardServer(queue: queue) { _ in
            var answer = HardServer.whole(blob)
            answer.chunk = max(2048, blob.count / 40)
            answer.delay = 0.02
            return answer
        }
        let bytes = makeBytes(server)
        defer { bytes.close() }
        let reader = try await PickedSong(bytes: bytes, named: nil).makeReader()
        let target = reference.count / 2 * 4 / 5
        try await reader.seek(to: Int64(target))
        let piece = try #require(try await reader.read())
        #expect(piece.frame == Int64(target))
        if kind != "mp3" {
            let count = min(piece.samples.count, reference.count - target * 2)
            #expect(ToolboxDecodingTests.largestDifference(piece.samples.prefix(count), reference[(target * 2)...].prefix(count)) < 1e-4)
        }
        #expect(server.asks.count <= 3)
    }

    /// Some servers answer `bytes=0-` with a 200 and still take ranges: a far seek asks there.
    @Test func aWholeAnswerToTheFirstRequestDoesntRuleOutRanges() async throws {
        let blob = noise(4 << 20)
        let server = HardServer(queue: queue) { ask in
            var answer = ask.offset == 0 ? HardServer.whole(blob) : HardServer.ranged(blob, ask)
            answer.chunk = 16 * 1024
            answer.delay = 0.02
            return answer
        }
        let bytes = makeBytes(server)
        defer { bytes.close() }
        _ = try await bytes.read(at: 0, count: 10)
        let far = 3 << 20
        #expect(Data(try await bytes.readFully(at: Int64(far), count: 5000)) == blob.subdata(in: far..<(far + 5000)))
        #expect(server.starts == [0, far])
    }

    @Test func noServerGetsMoreThanTheBudget() async throws {
        let blob = noise(50_000)
        // One new byte, then the connection is lost: each one looks like progress.
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.ranged(blob, ask)
            answer.body = answer.body.prefix(1)
            answer.isLost = true
            return answer
        }
        let budget = RequestBudget(burst: 5, interval: 0.1)
        let began = Date()
        // Loaded again (another login in the address), it's the same song: no new burst.
        for load in 0..<3 {
            let bytes = SongBytes(
                url: address.appending(queryItems: [URLQueryItem(name: "s", value: "\(load)")]), connections: server,
                retry: FeedRetry(waits: [0], window: 5, timeout: 30), queue: queue, heads: nil, budget: budget
            )
            let read = Task { try await bytes.readFully(at: 0, count: 1000) }
            try await Task.sleep(for: .milliseconds(400))
            read.cancel()
            bytes.close()
        }
        let most = 5 + Int(Date().timeIntervalSince(began) / 0.1) + 1
        #expect(server.asks.count > 5 && server.asks.count <= most)
    }

    @Test func theBudgetIsAtMost120InAMinuteAnd60InTheNext() {
        let budget = RequestBudget.shared
        let key = UUID().uuidString
        var now = 1000.0
        var counts = [0, 0]
        while now < 1120 {
            let wait = budget.wait(for: key, now: now)
            if wait == 0 { counts[now < 1060 ? 0 : 1] += 1 } else { now += wait }
        }
        #expect(counts[0] <= 121 && counts[1] <= 61)
    }

    @Test func anAnswerThatIsntTheSongsPartIsRefusedOnce() async throws {
        let blob = noise(10_000)
        let answers: [(HardServer.Ask) -> HardServer.Answer] = [
            // Another place than asked.
            { _ in HardServer.Answer(headers: ["Content-Range": "bytes 500-9999/10000"], body: blob) },
            // A compressed answer's place.
            { ask in
                var answer = HardServer.ranged(blob, ask)
                answer.headers["Content-Encoding"] = "gzip"
                return answer
            },
        ]
        for answer in answers {
            let server = HardServer(queue: queue, answer: answer)
            let bytes = makeBytes(server)
            await #expect(throws: SongBytes.Trouble.self) { try await bytes.read(at: 0, count: 10) }
            #expect(server.asks.count == 1)
            bytes.close()
        }
        // The whole of another length after a drop.
        let server = HardServer(queue: queue) { ask in
            ask.index == 0
                ? HardServer.Answer(headers: ["Content-Range": "bytes 0-9999/10000"], body: blob.prefix(5000), isLost: true)
                : HardServer.whole(blob + blob)
        }
        let bytes = makeBytes(server)
        await #expect(throws: SongBytes.Trouble.refused("another length")) { try await bytes.readFully(at: 0, count: 10_000) }
        #expect(server.asks.count == 2)
        bytes.close()
    }

    @Test func aCompressedSongIsReadWithoutItsLength() async throws {
        let blob = noise(100_000)
        let server = HardServer(queue: queue) { _ in
            HardServer.Answer(status: 200, headers: ["Content-Encoding": "gzip", "Content-Length": "60000"], body: blob)
        }
        let bytes = makeBytes(server)
        #expect(Data(try await bytes.readFully(at: 0, count: 200_000)) == blob)
        #expect(server.asks.map { $0.headers["Accept-Encoding"] } == ["identity"])
        bytes.close()
    }

    @Test func aPartWithNoWholeLengthIsTaken() async throws {
        let blob = noise(100_000)
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.ranged(blob, ask)
            answer.headers["Content-Range"] = "bytes \(ask.offset)-\(blob.count - 1)/*"
            if ask.index == 0 { answer.body = blob.prefix(40_000); answer.isLost = true }
            return answer
        }
        let bytes = makeBytes(server)
        #expect(Data(try await bytes.readFully(at: 0, count: 200_000)) == blob)
        #expect(server.starts == [0, 40_000])
        bytes.close()
    }

    // MARK: Errors after a drop (13), a dead spot (12), no progress (20)

    @Test(arguments: [429, 500, 520, 503])
    func aPassingErrorAfterADropIsTriedAgain(status: Int) async throws {
        let blob = noise(100_000)
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.ranged(blob, ask)
            if ask.index == 0 { answer.body = blob.prefix(40_000); answer.isLost = true }
            if ask.index == 1 || ask.index == 2 { return HardServer.Answer(status: status) }
            return answer
        }
        let bytes = makeBytes(server)
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(server.starts == [0, 40_000, 40_000, 40_000])
        bytes.close()
    }

    @Test(arguments: [401, 403, 404])
    func aRefusalAfterADropStopsAtOnce(status: Int) async throws {
        let blob = noise(100_000)
        let server = HardServer(queue: queue) { ask in
            guard ask.index == 0 else { return HardServer.Answer(status: status) }
            return HardServer.Answer(headers: ["Content-Range": "bytes 0-99999/100000"], body: blob.prefix(40_000), isLost: true)
        }
        let bytes = makeBytes(server)
        await #expect(throws: SongBytes.Trouble.refused("HTTP \(status)")) { try await bytes.readFully(at: 0, count: blob.count) }
        #expect(server.asks.count == 2)
        bytes.close()
    }

    @Test func theServersOwnWaitIsKeptButNotPastTheWindow() async throws {
        let blob = noise(1000)
        let server = HardServer(queue: queue) { ask in
            ask.index == 0 ? HardServer.Answer(status: 429, headers: ["Retry-After": "1"]) : HardServer.ranged(blob, ask)
        }
        let bytes = makeBytes(server)
        #expect(Data(try await bytes.readFully(at: 0, count: 1000)) == blob)
        #expect(server.gaps.count == 1 && server.gaps[0] >= 0.95)
        bytes.close()
        let long = HardServer(queue: queue) { ask in
            ask.index == 0 ? HardServer.Answer(status: 429, headers: ["Retry-After": "3600"]) : HardServer.ranged(blob, ask)
        }
        let other = makeBytes(long, window: 0.3)
        #expect(Data(try await other.readFully(at: 0, count: 1000)) == blob)
        other.close()
        let now = Date(timeIntervalSince1970: 1_445_412_470)
        #expect(SongBytes.retryAfter("Wed, 21 Oct 2015 07:28:00 GMT", now: now) == 10)
        #expect(SongBytes.retryAfter("soon", now: now) == nil && SongBytes.retryAfter(nil, now: now) == nil)
    }

    @Test(arguments: [true, false])
    func aSongLinedUpInADeadSpotOpensOnceRevived(isTranscode: Bool) async throws {
        final class Network: @unchecked Sendable { var isUp = false }
        let network = Network()
        let blob = try TranscodeFixtures.data("mp3", from: 0)
        let server = HardServer(queue: queue) { ask in
            guard network.isUp else { return HardServer.Answer(isRefused: true) }
            return isTranscode ? HardServer.transcode(blob, seconds: "4.0") : HardServer.ranged(blob, ask)
        }
        let bytes = makeBytes(server, window: 0.1)
        let song: any SongDecoder = isTranscode
            ? TranscodedSong(bytes: bytes, listedDuration: 4) { _ in true } : PickedSong(bytes: bytes, named: nil)
        bytes.warmUp()
        do {
            _ = try await song.open()
            Issue.record("opened with no network")
        } catch {
            #expect(PlayTrouble(error).isNetwork)
        }
        queue.sync { network.isUp = true }
        bytes.revive()
        #expect(try await song.open().sampleRate == 44100)
        #expect(try await song.makeReader().read() != nil)
        bytes.close()
    }

    @Test func aStreamCutAtTheSamePlaceEachTimeGivesUpWithItsWindow() async throws {
        let blob = noise(200_000)
        let server = HardServer(queue: queue) { _ in
            var answer = HardServer.transcode(blob.prefix(100_000), seconds: nil)
            answer.isLost = true
            return answer
        }
        // Tries far enough apart that the reader is waiting again when each one ends, as in the app (half a second at least).
        let bytes = makeBytes(server, window: 1, wait: 0.2)
        do {
            _ = try await bytes.readFully(at: 0, count: blob.count)
            Issue.record("read past the cut")
        } catch {
            #expect(PlayTrouble(error).isNetwork)
        }
        #expect(server.asks.count > 1 && server.asks.count < 15)
        bytes.close()
    }

    // MARK: A transcode's end (11, 14)

    /// AAC in ADTS from `from` to `to` seconds of a song.
    static func adts(from: Int = 0, to: Double) throws -> Data {
        let bytes = [UInt8](try TranscodeFixtures.data("aac", from: 0))
        var at = 0
        var frames: [Data] = []
        while let frame = MPEGFrames.adtsFrame(bytes, at: at), at + frame.length <= bytes.count {
            frames.append(Data(bytes[at..<at + frame.length]))
            at += frame.length
        }
        var out = Data()
        let first = from * 44100 / 1024
        for index in first..<max(first, Int(to * 44100 / 1024)) { out += frames[index % frames.count] }
        return out
    }

    private func seconds(_ samples: [Float]) -> Double { Double(samples.count / 2) / 44100 }

    @Test(arguments: [true, false])
    func aTranscodeEndingTooSoonGoesOn(seeksByTime: Bool) async throws {
        let server = HardServer(queue: queue) { ask in
            // Cut with a clean end 8 s in, then 8 s further, then whole.
            let cut = [8.0, 16.0, 30][min(2, ask.index)]
            return HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: cut), seconds: "30.0")
        }
        let song = makeSong(server, listed: 30, seeksByTime: seeksByTime)
        defer { song.bytes.close() }
        let decoded = try await TranscodeFixtures.readAll(try await song.makeReader())
        #expect(decoded.first == 0)
        #expect(abs(seconds(decoded.samples) - 30) < 0.2)
        #expect(abs((song.settledDuration ?? 0) - 30) < 0.2)
        // From about a second before each cut (or from the start, where the server takes no time).
        let from = server.asks.map(\.timeOffset)
        #expect(seeksByTime ? from.count == 3 && (6...7).contains(from[1]) && (14...15).contains(from[2]) : from == [0, 0, 0])
    }

    /// Listed at a minute, it's 20 s long: asked once more, then believed.
    @Test(arguments: [true, false])
    func aWrongListingDoesntLoopAtTheTrueEnd(seeksByTime: Bool) async throws {
        let server = HardServer(queue: queue) { ask in
            HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 20), seconds: "60.0")
        }
        let song = makeSong(server, listed: 60, seeksByTime: seeksByTime)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        #expect(abs(seconds(try await TranscodeFixtures.readAll(reader).samples) - 20) < 0.2)
        #expect(server.asks.count == 2)
        #expect(abs((song.settledDuration ?? 0) - 20) < 0.2)
        // Read again (Repeat One, a seek back): nothing more is asked.
        try await reader.seek(to: 19 * 44100)
        #expect(try await reader.read()?.frame == 19 * 44100)
        _ = try await TranscodeFixtures.readAll(reader)
        #expect(server.asks.count == 2)
    }

    @Test(arguments: [nil, "20.0", "22.0"] as [String?])
    func anEndNearTheListedLengthOrWithNoneAsksNothing(listed: String?) async throws {
        let server = HardServer(queue: queue) { ask in
            HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 19.5), seconds: listed)
        }
        let song = makeSong(server, listed: nil, seeksByTime: true)
        defer { song.bytes.close() }
        _ = try await TranscodeFixtures.readAll(try await song.makeReader())
        #expect(server.asks.count == 1)
    }

    /// The listing rounds up: nothing is left at the second asked for.
    @Test func aSeekToATranscodesVeryEndIsItsEndAndASeekBackPlays() async throws {
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 19.6), seconds: nil)
            if ask.timeOffset == 0 { answer.delay = 0.05 }
            return answer
        }
        let song = makeSong(server, listed: 20, seeksByTime: true)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        try await reader.seek(to: 20 * 44100)
        #expect(try await reader.read() == nil)
        #expect(server.asks.map(\.timeOffset) == [0, 20])
        try await reader.seek(to: 44100)
        #expect(try await reader.read()?.frame == 44100)
    }

    /// An empty answer anywhere else isn't the song's end (N127): it fails, and isn't passed over as played.
    @Test(arguments: [true, false]) func anEmptyAnswerInTheMiddleIsAFailure(serverSaysLength: Bool) async throws {
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.transcode(ask.timeOffset == 0 ? try! Self.adts(to: 40) : Data(), seconds: serverSaysLength ? "40.0" : nil)
            if ask.timeOffset == 0 { answer.delay = 0.05 }
            return answer
        }
        let song = makeSong(server, listed: 40, seeksByTime: true)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        await #expect(throws: (any Error).self) { try await reader.seek(to: 20 * 44100) }
        #expect(server.asks.map(\.timeOffset) == [0, 20])
        // Asked again, it starts over.
        #expect(try await song.makeReader().read()?.frame == 0)
    }

    @Test func anEmptyAnswerAfterACutIsAFailure() async throws {
        let server = HardServer(queue: queue) { ask in
            HardServer.transcode(ask.timeOffset == 0 ? try! Self.adts(to: 10) : Data(), seconds: "40.0")
        }
        let song = makeSong(server, listed: 40, seeksByTime: true)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        await #expect(throws: (any Error).self) { _ = try await TranscodeFixtures.readAll(reader) }
        #expect(song.settledDuration == nil)
    }

    /// The exact length is known by then (read to the end from a later second), and says it's the middle too.
    @Test func anEmptyAnswerToASeekBackIsAFailure() async throws {
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.transcode(ask.timeOffset == 20 ? Data() : try! Self.adts(from: ask.timeOffset, to: 40), seconds: "40.0")
            if ask.timeOffset == 0 { answer.delay = 0.05 }
            return answer
        }
        let song = makeSong(server, listed: 40, seeksByTime: true)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        try await reader.seek(to: 30 * 44100)
        _ = try await TranscodeFixtures.readAll(reader)
        #expect(song.settledDuration != nil)
        await #expect(throws: (any Error).self) { try await reader.seek(to: 20 * 44100) }
    }

    @MainActor
    @Test func inTheEngineAnEmptyAnswerInTheMiddleStopsTheSong() async throws {
        let server = HardServer(queue: FeedSession.queue) { ask in
            var answer = HardServer.transcode(ask.timeOffset == 0 ? try! Self.adts(to: 60) : Data(), seconds: nil)
            if ask.timeOffset == 0 { answer.delay = 0.1 }
            return answer
        }
        TranscodeOffsets.shared.set(true, for: URL(string: "https://end.example")!)
        let engine = SampleEngine(usesReceiver: true, connections: server)
        engine.volume = 0
        var events: [AudioEngineEvent] = []
        engine.onEvent = { events.append($0) }
        func source(_ id: String) -> SongSource {
            SongSource(url: URL(string: "https://end.example/rest/stream?id=\(id)&maxBitRate=128&format=aac")!,
                       kind: .transcoded(format: "aac", listedDuration: 60))
        }
        engine.load(source("middle"), start: 0, next: source("after"))
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        engine.seek(to: 30)
        #expect(await eventually(.seconds(10)) { events.contains { if case .failed = $0 { true } else { false } } })
        #expect(!events.contains(.advanced) && !events.contains(.ended))
        engine.stop()
    }

    @MainActor
    @Test func inTheEngineASeekToTheVeryEndEndsTheSong() async throws {
        let server = HardServer(queue: FeedSession.queue) { ask in
            var answer = HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 19.6), seconds: nil)
            if ask.timeOffset == 0 { answer.delay = 0.05 }
            return answer
        }
        TranscodeOffsets.shared.set(true, for: URL(string: "https://end.example")!)
        let engine = SampleEngine(usesReceiver: true, connections: server)
        engine.volume = 0
        var events: [AudioEngineEvent] = []
        engine.onEvent = { events.append($0) }
        engine.load(
            SongSource(url: URL(string: "https://end.example/rest/stream?id=end&maxBitRate=128&format=aac")!,
                       kind: .transcoded(format: "aac", listedDuration: 21)),
            start: 0, next: nil
        )
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        engine.seek(to: 20.5)
        #expect(await eventually(.seconds(10)) { events.contains(.ended) })
        #expect(!events.contains { if case .failed = $0 { true } else { false } })
        engine.stop()
    }

    /// With another song lined up, that one plays.
    @MainActor
    @Test func inTheEngineASeekToTheVeryEndMovesOnToTheNextSong() async throws {
        let server = HardServer(queue: FeedSession.queue) { ask in
            var answer = HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 59), seconds: nil)
            if ask.timeOffset == 0 { answer.delay = 0.1 }
            return answer
        }
        TranscodeOffsets.shared.set(true, for: URL(string: "https://end.example")!)
        let engine = SampleEngine(usesReceiver: true, connections: server)
        engine.volume = 0
        var events: [AudioEngineEvent] = []
        engine.onEvent = { events.append($0) }
        func source(_ id: String) -> SongSource {
            SongSource(url: URL(string: "https://end.example/rest/stream?id=\(id)&maxBitRate=128&format=aac")!,
                       kind: .transcoded(format: "aac", listedDuration: 60))
        }
        engine.load(source("first"), start: 0, next: source("second"))
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        engine.seek(to: 60)
        #expect(await eventually(.seconds(10)) {
            events.contains(.advanced) && engine.isSoundingNow && (engine.currentTime ?? 0) > 0.2
        })
        engine.stop()
    }

    // MARK: With N125's watch on every open (the merge of N123 and N125)

    /// Seeking twice while the server is silent: the first open, left behind after a second, asks for nothing more.
    @Test func anOpenCalledOffDoesntMoveTheStreamOfTheNext() async throws {
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.transcode(try! Self.adts(from: ask.timeOffset, to: 100), seconds: "100.0")
            if ask.timeOffset == 0 { answer.delay = 0.05 }
            return answer
        }
        let song = makeSong(server, listed: 100, seeksByTime: true)
        defer { song.bytes.close() }
        let loaded = LoadedSong(SongSource(url: address), connections: server, decoder: song)
        queue.suspend()
        let first = Task { try await SongOpening.open(loaded) { _ in 40 * 44100 }.frame }
        try await Task.sleep(for: .milliseconds(300))
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let second = Task {
            let opened = try await SongOpening.open(loaded) { _ in 80 * 44100 }
            return try await opened.reader.read()?.frame
        }
        try await Task.sleep(for: .milliseconds(200))
        queue.resume()
        #expect(try await second.value == 80 * 44100)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.asks.map(\.timeOffset) == [0, 80])
    }

    /// Asked to wait longer than a decoder may take to come back: that's the server's wait, not a stuck decoder.
    @Test func aServerAskingToWaitIsNoStuckDecoder() async throws {
        let blob = try Self.mp3(seconds: 5)
        let server = HardServer(queue: FeedSession.queue) { ask in
            ask.index == 0 ? HardServer.Answer(status: 429, headers: ["Retry-After": "12"]) : HardServer.ranged(blob, ask)
        }
        let url = URL(string: "https://music.example/rest/stream?id=told-to-wait")!
        let loaded = LoadedSong(SongSource(url: url, kind: .untouched(suffix: "mp3", contentType: nil)), connections: server)
        defer { loaded.bytes.close() }
        let opened = try await SongOpening.open(loaded) { _ in 0 }
        #expect(try await opened.reader.read() != nil)
        #expect(server.asks.count >= 2 && server.gaps[0] > 11)
        #expect(!TranscodeOnlySongs.shared.contains(url))
    }

    // MARK: The original in place of a transcode (1)

    /// An MP3 of `seconds`: the transcode's frames over and over (without its first, which may be a header's).
    static func mp3(seconds: Double) throws -> Data {
        let bytes = [UInt8](try TranscodeFixtures.data("mp3", from: 0))
        var at = Int(AudioContainer.tagLength(Array(bytes.prefix(12))))
        var frames: [Data] = []
        while let frame = MPEGFrames.mp3Frame(bytes, at: at), at + frame.length <= bytes.count {
            frames.append(Data(bytes[at..<at + frame.length]))
            at += frame.length
        }
        var out = Data()
        for index in 0..<Int(seconds * 44100 / 1152) { out += frames[1 + index % (frames.count - 1)] }
        return out
    }

    /// Within the quality limit Navidrome sends the original, whatever second is asked for.
    @Test(arguments: ["m4a", "mp3"])
    func aFarSeekInAnOriginalSentForALimitLandsThere(kind: String) async throws {
        let url = try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 30)
        let blob = kind == "m4a" ? try Data(contentsOf: url) : try Self.mp3(seconds: 30)
        let reference = try TestAudio.reference(url)
        let server = HardServer(queue: queue) { ask in
            var answer = HardServer.ranged(blob, ask)
            answer.headers["X-Content-Duration"] = "\(Double(reference.count / 2) / 44100)"
            answer.chunk = 2048
            answer.delay = 0.2
            return answer
        }
        let song = makeSong(server, listed: nil, seeksByTime: true)
        defer { song.bytes.close() }
        let reader = try await song.makeReader()
        let target = 25 * 44100
        try await reader.seek(to: Int64(target))
        var samples: [Float] = []
        let first = try #require(try await reader.read())
        #expect(first.frame == Int64(target))
        samples += first.samples
        // From there in the file, not from its start.
        #expect(server.starts.last! > blob.count * 3 / 4 && server.starts.last! < blob.count * 11 / 12)
        if kind == "m4a" {
            #expect(ToolboxDecodingTests.largestDifference(samples[...], reference[(target * 2)...].prefix(samples.count)) < 1e-4)
        }
        // Another seek goes straight to its place.
        let before = server.asks.count
        try await reader.seek(to: Int64(target / 2))
        #expect(try await reader.read()?.frame == Int64(target / 2))
        #expect(server.asks.dropFirst(before).allSatisfy { $0.offset > 0 })
        #expect(server.asks.count <= 8)
    }
}
