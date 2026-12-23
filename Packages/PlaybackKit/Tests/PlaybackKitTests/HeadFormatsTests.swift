import AudioToolbox
import Foundation
import SubsonicKit
import Testing
@testable import PlaybackKit

/// N96: song heads for every untouched format the own engine reads: which songs get one, how big it is per format,
/// what a song's first bytes show it needs (an MP3's or FLAC's cover skipped, an M4A's front `moov` whole, an M4A's
/// tail), the store's parts, and an MP3 and an M4A started from their heads with one request, from where they end.
@Suite struct HeadFormatsTests {
    private func song(
        _ id: String, suffix: String? = nil, contentType: String? = nil, kbps: Int? = 320, size: Int? = 9_000_000,
        rate: Int? = nil, channels: Int? = nil, bits: Int? = nil
    ) -> Song {
        var song = Song(id: id, title: id)
        song.suffix = suffix
        song.contentType = contentType
        song.bitRate = kbps
        song.size = size
        song.duration = 240
        song.samplingRate = rate
        song.channelCount = channels
        song.bitDepth = bits
        return song
    }

    // MARK: Which songs

    @MainActor
    @Test func everyUntouchedFormatTheOwnEngineReadsButNoTranscodeOrDownload() throws {
        let defaults = UserDefaults(suiteName: "HeadFormatsTests-\(UUID().uuidString)")!
        let player = PlayerModel(
            engine: FakeEngine(), defaults: defaults,
            queueFile: FileManager.default.temporaryDirectory.appending(path: "HeadFormatsTests-\(UUID().uuidString)/queue.json")
        )
        player.connect(client: try makeClient(server: FakeServer()), profileID: "profile", checksServerQueue: false)
        for suffix in ["flac", "mp3", "m4a", "m4b", "wav", "aiff", "caf", "aac"] {
            let url = player.ownEngineStream(for: song(suffix, suffix: suffix))
            #expect(url != nil, "\(suffix)")
            // The original file, as the player asks for it (no format given).
            #expect(url.map { SongHeads.name(for: $0) } == "\(suffix)-orig")
        }
        // Formats it doesn't read: Ogg goes as a transcode (D373), so no head; nothing at all for an unknown one.
        #expect(player.ownEngineStream(for: song("ogg", suffix: "ogg")) == nil)
        #expect(player.ownEngineStream(for: song("wma", suffix: "wma")) == nil)
        #expect(player.ownEngineStream(for: song("none")) == nil)
        // A listing whose clues disagree isn't taken.
        #expect(player.ownEngineStream(for: song("odd", suffix: "m4a", contentType: "audio/aac")) == nil)
        // Downloaded: never.
        player.localFile = { $0.id == "mp3" ? URL(filePath: "/tmp/x.mp3") : nil }
        #expect(player.ownEngineStream(for: song("mp3", suffix: "mp3")) == nil)
        player.localFile = nil
        // Transcoded on Wi-Fi (a bit rate set): never, whatever the format (D373).
        defaults.set(true, forKey: TranscodingSettings.enabledKey)
        defaults.set(128, forKey: TranscodingSettings.wifiBitRateKey)
        #expect(player.ownEngineStream(for: song("mp3", suffix: "mp3")) == nil)
        #expect(player.ownEngineStream(for: song("flac", suffix: "flac")) == nil)
    }

    // MARK: Sizes

    @Test func aHeadsFirstRequestPerFormat() throws {
        // MP3 320 kbit/s: 5 s of it and room for the tags.
        let mp3 = try #require(HeadSize.plan(for: song("a", suffix: "mp3"), seconds: 5))
        #expect(mp3 == HeadPlan(first: 200_000 + 512 * 1024, audio: 200_000, container: .mp3))
        // M4A 256 kbit/s, on mobile data's 2 s.
        let m4a = try #require(HeadSize.plan(for: song("a", suffix: "m4a", kbps: 256), seconds: 2))
        #expect(m4a == HeadPlan(first: 64_000 + 512 * 1024, audio: 64_000, container: .mp4))
        // PCM from its sample rate, channels and sample size, with a small header's room.
        let wav = try #require(HeadSize.plan(for: song("a", suffix: "wav", kbps: 1411, size: 40_000_000, rate: 44100, channels: 2, bits: 16), seconds: 5))
        #expect(wav == HeadPlan(first: 882_000 + 64 * 1024, audio: 882_000, container: .wave))
        let aiff = try #require(HeadSize.plan(for: song("a", suffix: "aiff", size: 40_000_000, rate: 48000, channels: 1, bits: 24), seconds: 5))
        #expect(aiff.audio == 720_000)
        // Hi-res PCM: capped, as hi-res FLAC.
        let hiRes = try #require(HeadSize.plan(for: song("a", suffix: "wav", size: 200_000_000, rate: 96000, channels: 2, bits: 24), seconds: 5))
        #expect(hiRes.first == HeadSize.cap && hiRes.audio == HeadSize.cap - HeadSize.headerRoom)
        // Raw AAC: a small header's room too.
        #expect(HeadSize.plan(for: song("a", suffix: "aac", kbps: 256), seconds: 5)?.first == Int64(160_000 + 64 * 1024))
        // FLAC as before (N89).
        #expect(HeadSize.plan(for: song("a", suffix: "flac", kbps: 1000, size: 30_000_000), seconds: 5)?.first == Int64(625_000 + 512 * 1024))
    }

    // MARK: What the first bytes show

    private func id3(size: Int) -> [UInt8] {
        [0x49, 0x44, 0x33, 3, 0, 0] + [21, 14, 7, 0].map { UInt8((size >> $0) & 0x7F) } + [UInt8](repeating: 0, count: size)
    }

    private func box(_ type: String, size: Int, body: [UInt8] = []) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8((size >> $0) & 0xFF) } + Array(type.utf8) + body
    }

    /// `layout` padded with zeros to `count` bytes (what a first request brings).
    private func start(_ layout: [UInt8], count: Int) -> Data {
        Data(layout.prefix(count) + [UInt8](repeating: 0, count: max(0, count - layout.count)))
    }

    private let mp3Plan = HeadPlan(first: 200_000 + 512 * 1024, audio: 200_000, container: .mp3)

    @Test func anMP3sLargeCoverIsSkipped() throws {
        let first = Int(mp3Plan.first)
        // 1.7 MB of tags (a cover), as many of the library's MP3s: only 16 KB of the start, then 5 s from the frames.
        let big = start(id3(size: 1_719_879), count: first)
        let rest = try #require(HeadSize.rest(of: mp3Plan, start: big, total: 9_000_000))
        #expect(rest.keep == HeadSize.skippedStartKept)
        #expect(rest.more == [1_719_889..<1_919_889])
        // 566 KB of tags: the frames start just past the first request, which goes on to 5 s past them.
        let middle = start(id3(size: 566_096), count: first)
        #expect(try #require(HeadSize.rest(of: mp3Plan, start: middle, total: 9_000_000)).more == [Int64(first)..<766_106])
        #expect(try #require(HeadSize.rest(of: mp3Plan, start: middle, total: 9_000_000)).keep == Int64(first))
        // Small tags: the first request is the head.
        let small = start(id3(size: 54_497), count: first)
        let none = try #require(HeadSize.rest(of: mp3Plan, start: small, total: 9_000_000))
        #expect(none.keep == Int64(first) && none.more.isEmpty)
    }

    @Test func aFLACsLargePictureIsSkippedFromItsNextBlock() throws {
        let plan = HeadPlan(first: 625_000 + 512 * 1024, audio: 625_000, container: .flac)
        let picture = 1_500_000
        let layout = Array("fLaC".utf8) + [0, 0, 0, 34] + [UInt8](repeating: 0, count: 34)
            + [0x86, UInt8(picture >> 16), UInt8((picture >> 8) & 0xFF), UInt8(picture & 0xFF)]
        let audio = Int64(layout.count + picture)
        let rest = try #require(HeadSize.rest(of: plan, start: start(layout, count: Int(plan.first)), total: 30_000_000))
        // FLAC's start is kept whole (its seek table is read); the audio from the frames on.
        #expect(rest.keep == plan.first)
        #expect(rest.more == [audio..<(audio + 625_000)])
    }

    private let m4aPlan = HeadPlan(first: 160_000 + 512 * 1024, audio: 160_000, container: .mp4)

    @Test func anM4AsFrontMoovIsKeptWholeWithItsPadding() throws {
        // As the library's: `ftyp`, a 300 KB `moov` (its cover in it), 400 KB of `free`, then the audio.
        let layout = box("ftyp", size: 32, body: [UInt8](repeating: 0, count: 24)) + box("moov", size: 300_000)
        var bytes = [UInt8](start(layout, count: 300_032))
        bytes += box("free", size: 400_000) + [UInt8](repeating: 0, count: 399_992) + box("mdat", size: 6_000_000)
        let first = Int(m4aPlan.first)
        let rest = try #require(HeadSize.rest(of: m4aPlan, start: start(bytes, count: first), total: 6_700_032))
        // The `mdat` header lies past the first request: the audio starts there at the earliest.
        #expect(rest.keep == Int64(first))
        #expect(rest.more == [Int64(first)..<(700_032 + 160_000)])
        // Seen in the first request: exactly past its header.
        let wider = HeadPlan(first: 800_000, audio: 160_000, container: .mp4)
        #expect(try #require(HeadSize.rest(of: wider, start: start(bytes, count: 800_000), total: 6_700_032)).more
            == [800_000..<(700_040 + 160_000)])
    }

    @Test func anM4AWithItsMoovAtTheEndKeepsItsTail() throws {
        let mdat = 6_000_000
        let layout = box("ftyp", size: 32, body: [UInt8](repeating: 0, count: 24)) + box("mdat", size: mdat)
        let total = Int64(32 + mdat + 400_000)
        let rest = try #require(HeadSize.rest(of: m4aPlan, start: start(layout, count: Int(m4aPlan.first)), total: total))
        #expect(rest.keep == m4aPlan.first)
        #expect(rest.more == [Int64(32 + mdat)..<total])
        // A tail over the limit isn't kept: that start costs the request it does today.
        let large = Int64(32 + mdat) + HeadSize.tailLimit + 1
        #expect(try #require(HeadSize.rest(of: m4aPlan, start: start(layout, count: Int(m4aPlan.first)), total: large)).more.isEmpty)
    }

    @Test func aFragmentedM4AGetsNoHead() throws {
        // `mvex` in its `moov`, or a `moof` after it: the own engine doesn't read it.
        let mvex = box("ftyp", size: 16, body: [UInt8](repeating: 0, count: 8))
            + box("moov", size: 32, body: box("mvhd", size: 16, body: [UInt8](repeating: 0, count: 8)) + box("mvex", size: 8))
        #expect(HeadSize.rest(of: m4aPlan, start: start(mvex, count: 4096), total: 40_000_000) == nil)
        let moof = box("ftyp", size: 16, body: [UInt8](repeating: 0, count: 8)) + box("moov", size: 16, body: [UInt8](repeating: 0, count: 8))
            + box("moof", size: 8)
        #expect(HeadSize.rest(of: m4aPlan, start: start(moof, count: 4096), total: 40_000_000) == nil)
    }

    @Test func aWAVsHeaderIsWalkedToItsData() throws {
        let plan = HeadPlan(first: 64_000, audio: 32_000, container: .wave)
        // A 100 KB `LIST` chunk (tags) before the data.
        var layout = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVE".utf8)
        layout += Array("fmt ".utf8) + [16, 0, 0, 0] + [UInt8](repeating: 0, count: 16)
        layout += Array("LIST".utf8) + [0xA0, 0x86, 0x01, 0] + [UInt8](repeating: 0, count: 100_000)
        layout += Array("data".utf8) + [0, 0, 0, 0]
        let rest = try #require(HeadSize.rest(of: plan, start: start(layout, count: 64_000), total: 50_000_000))
        // The data chunk's header lies past the first request: read through to it, in order.
        #expect(rest.more == [64_000..<(36 + 8 + 100_000 + 32_000)])
        let wider = HeadPlan(first: 200_000, audio: 32_000, container: .wave)
        #expect(try #require(HeadSize.rest(of: wider, start: start(layout, count: 200_000), total: 50_000_000)).more.isEmpty)
    }

    // MARK: The store

    @Test func aHeadsPartsAreKeptAndReadBack() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "HeadFormatsTests-\(UUID().uuidString)")
        let heads = SongHeads(root: root)
        heads.use(profile: "profile-1")
        defer { heads.wipe() }
        let url = URL(string: "https://music.example/rest/stream?id=s1&format=raw")!
        let head = SongHeads.Head(
            parts: [.init(offset: 0, bytes: Data(repeating: 1, count: 100)), .init(offset: 900, bytes: Data(repeating: 2, count: 100))],
            total: 1000
        )
        #expect(head.length == 200 && head.resume == 100)
        heads.keep(head, for: url)
        #expect(heads.head(for: url) == head)
        // An MP3's: the stream goes on after its audio part.
        let skipped = SongHeads.Head(
            parts: [.init(offset: 0, bytes: Data(count: 16)), .init(offset: 500, bytes: Data(count: 100))], total: 1000
        )
        #expect(skipped.resume == 600)
        // Overlapping parts, or every byte: not kept.
        heads.discard(for: url)
        heads.keep(.init(parts: [.init(offset: 0, bytes: Data(count: 100)), .init(offset: 50, bytes: Data(count: 10))], total: 1000), for: url)
        #expect(!heads.has(url))
        heads.keep(.init(parts: [.init(offset: 0, bytes: Data(count: 500)), .init(offset: 500, bytes: Data(count: 500))], total: 1000), for: url)
        #expect(!heads.has(url))
        // A head kept by 1.1.2 (N89's file) still reads, as its one part.
        var old = Data("NXH1".utf8)
        withUnsafeBytes(of: UInt64(1000).bigEndian) { old.append(contentsOf: $0) }
        old.append(Data(repeating: 3, count: 50))
        #expect(SongHeads.decode(old) == SongHeads.Head(bytes: Data(repeating: 3, count: 50), total: 1000))
        #expect(SongHeads.decode(SongHeads.encode(head)) == head)
    }

    // MARK: Starting from a head

    private let queue = DispatchQueue(label: "test.head-formats")

    /// The head `plan` makes of `blob`, fetched as the preloader does, kept for `url`.
    private func preload(_ blob: Data, plan: HeadPlan, url: URL, into heads: SongHeads) async throws -> SongHeads.Head {
        let server = BlobConnections(queue: FeedSession.queue, blob: blob)
        let head = try await FeedHeadFetcher(connections: server).fetch(url, plan: plan, unmeteredOnly: true)
        heads.keep(head, for: url)
        #expect(heads.has(url))
        return head
    }

    private func store() -> SongHeads {
        let heads = SongHeads(root: FileManager.default.temporaryDirectory.appending(path: "HeadFormatsTests-\(UUID().uuidString)"))
        heads.use(profile: "profile-1")
        return heads
    }

    @Test func anMP3StartsFromItsHeadPastItsCover() async throws {
        // The test MP3 behind a 300 KB tag (a cover), its own small tag dropped.
        let original = Array(try Data(contentsOf: ToolboxDecodingTests.mp3))
        let frames = original[Int(AudioContainer.tagLength(original))...]
        let blob = Data(id3(size: 300_000) + frames)
        let expected = try await ToolboxDecodingTests.decode(try await ToolboxDecodingTests.open(SongBytes(url: try ToolboxDecodingTests.mp3)).0)
        let heads = store()
        defer { heads.wipe() }
        let url = URL(string: "https://music.example/rest/stream?id=mp3&format=raw")!
        let plan = HeadPlan(first: 100_000, audio: 20_000, container: .mp3)
        let head = try await preload(blob, plan: plan, url: url, into: heads)
        #expect(head.parts.map(\.offset) == [0, 300_010])
        #expect(head.length == HeadSize.skippedStartKept + 20_000)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.chunkDelay = 0.005
        let bytes = SongBytes(url: url, connections: connections, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads)
        #expect(bytes.headLength == head.length)
        let (song, _) = try await ToolboxDecodingTests.open(bytes)
        #expect(try await ToolboxDecodingTests.decode(song) == expected)
        // One request, from where the head's audio ends: never the cover.
        #expect(queue.sync { connections.starts } == [320_010])
        bytes.close()
    }

    @Test func anM4AWithItsMoovAtTheEndStartsFromItsHeadAndTail() async throws {
        let original = try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 60)
        let reference = try TestAudio.reference(original)
        let (file, moovOffset) = try ToolboxDecodingTests.moovLast(original)
        let blob = try Data(contentsOf: file)
        let heads = store()
        defer { heads.wipe() }
        let url = URL(string: "https://music.example/rest/stream?id=m4a&format=raw")!
        let plan = HeadPlan(first: 64_000, audio: 32_000, container: .mp4)
        let head = try await preload(blob, plan: plan, url: url, into: heads)
        #expect(head.parts.map(\.offset) == [0, moovOffset])
        #expect(head.parts.last?.end == Int64(blob.count))
        // The system's writer leaves room before the audio: the head reaches 32 KB past where the audio starts.
        #expect(head.resume >= 64_000 && head.resume == head.parts[0].end)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.chunk = 4096
        connections.chunkDelay = 0.01
        let bytes = SongBytes(url: url, connections: connections, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads)
        let (song, info) = try await ToolboxDecodingTests.open(bytes)
        #expect(info.format.frameCount == Int64(reference.count / 2))
        let decoded = try await ToolboxDecodingTests.decode(song)
        #expect(decoded.count == reference.count)
        #expect(ToolboxDecodingTests.largestDifference(decoded[...], reference[...]) < 1e-6)
        // One request, from the head's end: the `moov` came with the head, and the request stopped at it.
        #expect(queue.sync { connections.starts } == [head.resume])
        bytes.close()
    }

    @Test func anM4AsHeadThatDoesntMatchTheServerIsThrownAway() async throws {
        let (file, _) = try ToolboxDecodingTests.moovLast(try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 10))
        let blob = try Data(contentsOf: file)
        let heads = store()
        defer { heads.wipe() }
        let url = URL(string: "https://music.example/rest/stream?id=m4a&format=raw")!
        _ = try await preload(blob, plan: HeadPlan(first: 16_000, audio: 8_000, container: .mp4), url: url, into: heads)
        // The file changed on the server (retagged): another length.
        let connections = BlobConnections(queue: queue, blob: blob + Data(count: 1000))
        let bytes = SongBytes(url: url, connections: connections, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads)
        do {
            _ = try await bytes.readFully(at: 0, count: blob.count)
            Issue.record("A stale head was played on")
        } catch let trouble as SongBytes.Trouble {
            #expect(trouble == .staleHead)
        }
        #expect(!heads.has(url))
        bytes.close()
    }
}
