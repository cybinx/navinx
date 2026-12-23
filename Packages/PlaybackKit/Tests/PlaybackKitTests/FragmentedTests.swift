import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// N98 (D383): a fragmented MP4 (`moof`/`mvex`) streamed untouched is found by its bytes (at the open, or by a head
/// fetched ahead), remembered for the session, and played as the server's transcode on the own engine.
/// `fragmented-sweep.m4a`: 4 s of the N94 sweep, AAC 128 kbps, written by the system's own encoder as fragments
/// (`ftyp`, `moov` with `mvex`, then `moof`/`mdat` pairs, the layout of `api`'s 24 such files); no music.
@MainActor
@Suite(.serialized) struct FragmentedTests {
    let queue = DispatchQueue(label: "test.fragmented")

    static func fixture() throws -> Data {
        try Data(contentsOf: ToolboxDecodingTests.fixture("fragmented-sweep.m4a"))
    }

    /// A stream address of a song of its own, as the player makes one: the login (`s`) changes every time.
    static func address(_ id: String, host: String = "music.example", salt: String = UUID().uuidString, query: String = "format=raw") -> URL {
        URL(string: "https://\(host)/rest/stream?u=a&t=x&s=\(salt)&id=\(id)&\(query)")!
    }

    static func untouched(_ url: URL) -> SongSource {
        SongSource(url: url, kind: .untouched(suffix: "m4a", contentType: "audio/mp4"))
    }

    private func streamed(_ blob: Data, url: URL) -> SongBytes {
        let connections = BlobConnections(queue: queue, blob: blob)
        let bytes = SongBytes(url: url, connections: connections, retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue)
        bytes.allowsSequential = true
        return bytes
    }

    @Test func theOpenFindsAFragmentedStreamAndRemembersItBySongNotByAddress() async throws {
        let id = "frag-\(UUID().uuidString)"
        let url = Self.address(id)
        let bytes = streamed(try Self.fixture(), url: url)
        defer { bytes.close() }
        do {
            _ = try await PickedSong(bytes: bytes, named: .mp4).open()
            Issue.record("a fragmented MP4 opened")
        } catch {
            #expect(PlayTrouble(error).isUnplayable)
            #expect(PlayTrouble(error).message.contains("fragmented"))
        }
        // Another login and another quality: the same song.
        #expect(TranscodeOnlySongs.shared.contains(Self.address(id, query: "maxBitRate=128&format=aac")))
        #expect(!TranscodeOnlySongs.shared.contains(Self.address("other-\(UUID().uuidString)")))
        #expect(!TranscodeOnlySongs.shared.contains(Self.address(id, host: "other.example")))
        // An M4A written the usual way isn't noted, and opens.
        let plainID = "plain-\(UUID().uuidString)"
        let plain = streamed(try Data(contentsOf: ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 1)), url: Self.address(plainID))
        defer { plain.close() }
        _ = try await PickedSong(bytes: plain, named: .mp4).open()
        #expect(!TranscodeOnlySongs.shared.contains(Self.address(plainID)))
    }

    /// A downloaded one: since N99 (D384) it opens on the own engine (`FragmentedFileSong`, `FragmentedFileTests`),
    /// and is never asked as a transcode (there's no server offline).
    @Test func aDownloadedFragmentedFileOpensOnTheOwnEngine() async throws {
        let url = try ToolboxDecodingTests.fixture("fragmented-sweep.m4a")
        #expect(AudioContainer.head(ofFile: url).flatMap(AudioContainer.sniff) == .mp4)
        let format = try await PickedSong(bytes: SongBytes(url: url), named: nil).open()
        #expect(format.frameCount == 177_088)
        #expect(TranscodeFallback.source(for: SongSource(url: url, kind: .file), defaults: .standard) == nil)
    }

    @Test func aHeadFetchedAheadFindsItFirst() async throws {
        let id = "head-\(UUID().uuidString)"
        let fetcher = FeedHeadFetcher(connections: BlobConnections(queue: queue, blob: try Self.fixture()))
        await #expect(throws: HeadFetchError.refused) {
            _ = try await fetcher.fetch(Self.address(id), plan: HeadPlan(first: 8192, audio: 4096, container: .mp4), unmeteredOnly: false)
        }
        #expect(TranscodeOnlySongs.shared.contains(Self.address(id)))
    }

    @Test func thePlayerGoesStraightToTheTranscodeOnceItsKnown() throws {
        let rig = try Rig()
        var song = song("f-\(UUID().uuidString)")
        song.suffix = "m4a"
        song.contentType = "audio/mp4"
        rig.player.playSong(song, playlist: [song])
        let first = try #require(rig.engine.loadedSources.last)
        #expect(first.kind == .untouched(suffix: "m4a", contentType: "audio/mp4"))
        TranscodeOnlySongs.shared.note(first.url)
        let other = PlaybackKitTests.song("o-\(UUID().uuidString)")
        rig.player.playSong(other, playlist: [other])
        rig.player.playSong(song, playlist: [song])
        let again = try #require(rig.engine.loadedSources.last)
        #expect(again.kind == .transcoded(format: "mp3", listedDuration: 200))
        let items = URLComponents(url: again.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "maxBitRate", value: "320")))
        // No head is fetched ahead for it any more: it's a transcode now.
        #expect(rig.player.ownEngineStream(for: song) == nil)
    }

    /// End to end: the untouched stream opened, found fragmented, and asked as the transcode (MP3 320) where it
    /// stood; a seek past what's fetched asks the transcode again from that second (`timeOffset`) and lands there.
    @Test func itPlaysAsATranscodeOnTheOwnEngineAndSeeks() async throws {
        let host = "n98.example"
        TranscodeOffsets.shared.set(true, for: URL(string: "https://\(host)")!)
        let blob = BlobConnections(queue: queue, blob: try Self.fixture())
        let transcode = TranscodeServer(
            queue: queue, streams: [0: try TranscodeFixtures.data("mp3", from: 0), 2: try TranscodeFixtures.data("mp3", from: 2)]
        )
        transcode.chunk = 1024
        transcode.chunkDelay = 0.05
        let connections = Split(original: blob, transcode: transcode)
        let engine = SampleEngine(usesReceiver: true, connections: connections)
        engine.volume = 0
        let settings = UserDefaults(suiteName: "n98.\(UUID().uuidString)")!
        engine.standIn = { source, _ in TranscodeFallback.source(for: source, defaults: settings) }
        var failures: [String] = []
        engine.onEvent = { if case .failed(let message, _) = $0 { failures.append(message) } }
        let url = Self.address("e2e-\(UUID().uuidString)", host: host)
        engine.load(Self.untouched(url), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        #expect(failures.isEmpty, "\(failures)")
        #expect(TranscodeOnlySongs.shared.contains(url))
        let asked = try #require(transcode.addresses.first)
        let items = URLComponents(url: asked, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "format", value: "mp3")) && items.contains(URLQueryItem(name: "maxBitRate", value: "320")))
        // 2.5 s in, before the stream has got there: asked again from 2 s.
        engine.seek(to: 2.5)
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow && (engine.currentTime ?? 0) > 2.5 })
        #expect(transcode.offsets.contains(2))
        let landed = engine.currentTime ?? 0
        #expect(landed < 3.2, "\(landed)")
        #expect(failures.isEmpty)
        engine.stop()
    }

    // MARK: With a quality limit on (N97, D413)

    /// Plays `source` against a server with Navidrome 0.64.2's rule: the original (`blob`, listed as `suffix`, within
    /// any limit asked for) unless a format other than its own is named.
    private func play(
        _ source: SongSource, original blob: Data, suffix: String, converted: String = "mp3"
    ) async throws -> (failures: [String], plays: Bool, asked: [String]) {
        let transcode = TranscodeServer(queue: queue, streams: [0: converted.isEmpty ? Data(count: 40_000) : try TranscodeFixtures.data(converted, from: 0)])
        let connections = Split(original: BlobConnections(queue: queue, blob: blob), transcode: transcode, suffix: suffix)
        let engine = SampleEngine(usesReceiver: true, connections: connections)
        engine.volume = 0
        let settings = UserDefaults(suiteName: "n97.\(UUID().uuidString)")!
        engine.standIn = { source, _ in TranscodeFallback.source(for: source, defaults: settings) }
        var failures: [String] = []
        engine.onEvent = { if case .failed(let message, _) = $0 { failures.append(message) } }
        engine.load(source, start: 0, next: nil)
        engine.play()
        let plays = await eventually(.seconds(10)) { !failures.isEmpty || (engine.isSoundingNow && (engine.currentTime ?? 0) > 0.5) } && failures.isEmpty
        engine.stop()
        // Each song's quality once, in order (a file is asked in several ranges).
        var asked: [String] = []
        for ask in connections.asked where asked.last != ask { asked.append(ask) }
        return (failures, plays, asked)
    }

    private func limited(_ format: String?, suffix: String) -> SongSource {
        SongSource(
            url: Self.address("q-\(UUID().uuidString)", query: "maxBitRate=192" + (format.map { "&format=\($0)" } ?? "")),
            kind: .transcoded(format: format, listedDuration: 4), originalSuffix: suffix
        )
    }

    /// A: Format "Original" with a limit: the server sends the fragmented original (no bit rate listed), which can't play.
    @Test func aFragmentedOriginalSentForALimitIsAskedAsMP3AtTheSameLimit() async throws {
        let result = try await play(limited(nil, suffix: "m4a"), original: try Self.fixture(), suffix: "m4a")
        #expect(result.plays, "\(result.failures)")
        #expect(result.asked == ["192 -", "192 mp3"])
    }

    /// B: an MP3 within the limit comes as it is; one starting with damage opens by its listed name.
    @Test func anMP3OriginalStartingWithNothingPlaysByItsName() async throws {
        let padded = try Data(count: 700) + Data(contentsOf: ToolboxDecodingTests.mp3)
        let result = try await play(limited("mp3", suffix: "mp3"), original: padded, suffix: "mp3")
        #expect(result.plays, "\(result.failures)")
        #expect(result.asked == ["192 mp3"])
    }

    /// B, one that can't play at all: asked as AAC, since MP3 would bring the same file; and never more than once.
    @Test func anMP3OriginalThatCantPlayIsAskedAsAACOnce() async throws {
        let nothing = Data(count: 60_000)
        let result = try await play(limited("mp3", suffix: "MP3"), original: nothing, suffix: "mp3", converted: "aac")
        #expect(result.plays, "\(result.failures)")
        #expect(result.asked == ["192 mp3", "192 aac"])
        let untouched = SongSource(url: Self.address("q-\(UUID().uuidString)"), kind: .untouched(suffix: "mp3", contentType: nil))
        let other = try await play(untouched, original: nothing, suffix: "mp3", converted: "aac")
        #expect(other.plays && other.asked == ["- raw", "320 aac"], "\(other)")
        let hopeless = try await play(limited("mp3", suffix: "mp3"), original: nothing, suffix: "mp3", converted: "")
        #expect(hopeless.failures.count == 1 && hopeless.asked == ["192 mp3", "192 aac"], "\(hopeless.asked)")
    }

    @Test func onceKnownItIsAskedConvertedStraightAwayWithALimitToo() throws {
        let rig = try Rig()
        rig.defaults.set(true, forKey: TranscodingSettings.enabledKey)
        rig.defaults.set(192, forKey: TranscodingSettings.wifiBitRateKey)
        rig.defaults.set("raw", forKey: TranscodingSettings.formatKey)
        rig.player.isOnMobileData = { false }
        var song = song("l-\(UUID().uuidString)")
        song.suffix = "m4a"
        let other = PlaybackKitTests.song("o-\(UUID().uuidString)")
        rig.player.playSong(song, playlist: [song])
        let first = try #require(rig.engine.loadedSources.last)
        #expect(first.kind == .transcoded(format: nil, listedDuration: 200))
        let standIn = try #require(rig.engine.standIn?(first, true))
        #expect(standIn.url.params["format"] == "mp3" && standIn.url.params["maxBitRate"] == "192")
        #expect(rig.engine.standIn?(standIn, true) == nil)
        rig.player.playSong(other, playlist: [other])
        rig.player.playSong(song, playlist: [song])
        #expect(rig.engine.loadedSources.last?.kind == .transcoded(format: "mp3", listedDuration: 200))
    }

    /// The original file by range, the transcode (an address asking a format other than `raw`) as it's made.
    private final class Split: FeedConnections, @unchecked Sendable {
        let original: BlobConnections
        let transcode: TranscodeServer
        var generation: Int { original.generation }

        /// The original's own suffix: that format, or none, brings the original too (Navidrome, within the limit).
        let suffix: String?
        private let lock = NSLock()
        private var qualities: [String] = []
        /// Each request's bit rate and format.
        var asked: [String] { lock.withLock { qualities } }

        init(original: BlobConnections, transcode: TranscodeServer, suffix: String? = nil) {
            self.suffix = suffix
            self.original = original
            self.transcode = transcode
        }

        func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
            let params = request.url?.params ?? [:]
            let format = params["format"]
            lock.withLock { qualities.append("\(params["maxBitRate"] ?? "-") \(format ?? "-")") }
            let isOriginal = format == "raw" || (suffix != nil && (format == nil || format == suffix))
            return isOriginal ? original.start(request, handler: handler) : transcode.start(request, handler: handler)
        }

        func renew(ifStill generation: Int) {
            original.renew(ifStill: generation)
        }

        func whenRenewed(_ action: @escaping @Sendable () -> Void) {
            original.whenRenewed(action)
        }

        func networkChanged() {
            original.networkChanged()
            transcode.networkChanged()
        }
    }
}
