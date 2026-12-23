import Foundation
import SubsonicKit
import Testing
@testable import PlaybackKit

/// N89 (D368): song heads fetched ahead for the own engine: what's allowed on which network, how big a head
/// is, what's chosen, how the store keeps and drops them, and a stream starting from one.
@Suite struct HeadPreloadTests {
    private func song(_ id: String, kbps: Int? = 1000, size: Int? = 30_000_000, duration: Int? = 240) -> Song {
        var song = Song(id: id, title: id)
        song.bitRate = kbps
        song.size = size
        song.duration = duration
        return song
    }

    private func stream(_ id: String, salt: String = "abc") -> URL {
        URL(string: "https://music.example/rest/stream?u=api&t=\(salt)&s=\(salt)&id=\(id)&format=raw")!
    }

    private func network(
        connected: Bool = true, unmetered: Bool = true, constrained: Bool = false, lowPower: Bool = false, minimal: Bool = false
    ) -> PreloadNetwork {
        PreloadNetwork(
            isConnected: connected, isUnmetered: unmetered, isConstrained: constrained, isLowPower: lowPower, isLinkMinimal: minimal
        )
    }

    private func store(limit: Int64 = SongHeads.standardLimit, now: @escaping @Sendable () -> Date = { Date() }) -> SongHeads {
        let root = FileManager.default.temporaryDirectory.appending(path: "HeadPreloadTests-\(UUID().uuidString)")
        let heads = SongHeads(root: root, limit: limit, now: now)
        heads.use(profile: "profile-1")
        return heads
    }

    // MARK: The network

    @Test func whatEachNetworkAllows() {
        #expect(PreloadAllowance.on(network()) == .full)
        #expect(PreloadAllowance.full.queueSongs == 2 && PreloadAllowance.full.headSeconds == 5 && PreloadAllowance.full.pagesAndHome)
        #expect(PreloadAllowance.full.unmeteredOnly)
        // Mobile data: only the next song, a 2 s head.
        let mobile = PreloadAllowance.on(network(unmetered: false))
        #expect(mobile == .mobile && mobile.queueSongs == 1 && mobile.headSeconds == 2 && !mobile.pagesAndHome)
        // Nothing offline, in Low Data Mode, in Low Power Mode or on a minimal link.
        #expect(PreloadAllowance.on(.offline) == .none)
        #expect(PreloadAllowance.on(network(unmetered: false, constrained: true)) == .none)
        #expect(PreloadAllowance.on(network(lowPower: true)) == .none)
        #expect(PreloadAllowance.on(network(minimal: true)) == .none)
        #expect(PreloadAllowance.on(network(unmetered: false, lowPower: true)) == .none)
    }

    // MARK: Sizes

    @Test func aHeadIsTheRateForTheSecondsAndRoomForTheHeader() {
        #expect(HeadSize.bytes(for: song("a", kbps: 1000), seconds: 5) == Int64(625_000 + 512 * 1024))
        #expect(HeadSize.bytes(for: song("a", kbps: 1000), seconds: 2) == Int64(250_000 + 512 * 1024))
        // No rate given: from the size and length.
        #expect(HeadSize.bytes(for: song("a", kbps: nil, size: 24_000_000, duration: 240), seconds: 5) == Int64(500_000 + 512 * 1024))
        // Hi-res: capped.
        #expect(HeadSize.bytes(for: song("a", kbps: 9216, size: 200_000_000), seconds: 5) == HeadSize.cap)
        // A song no bigger than its head would be: no head.
        #expect(HeadSize.bytes(for: song("a", kbps: 1000, size: 900_000, duration: 7), seconds: 5) == nil)
    }

    // MARK: Choosing

    @Test func theQueueGoesFirstAndPagesOnlyOnWiFi() {
        let wanted: [PreloadPlace: [Song]] = [
            .home: [song("h1")], .page: [song("p1"), song("p2"), song("q1")], .queue: [song("q1"), song("q2")],
        ]
        let full = HeadPreloader.plan(
            wanted: wanted, allowance: .full, refused: [], streamURL: { stream($0.id) }, hasHead: { _ in false }
        )
        #expect(full.map(\.song.id) == ["q1", "q2", "p1", "p2", "h1"])
        #expect(full.allSatisfy { $0.unmeteredOnly })
        let mobile = HeadPreloader.plan(
            wanted: wanted, allowance: .mobile, refused: [], streamURL: { stream($0.id) }, hasHead: { _ in false }
        )
        #expect(mobile.map(\.song.id) == ["q1"])
        #expect(mobile.first?.plan.first == Int64(250_000 + 512 * 1024))
        let nothing = HeadPreloader.plan(
            wanted: wanted, allowance: .none, refused: [], streamURL: { stream($0.id) }, hasHead: { _ in false }
        )
        #expect(nothing.isEmpty)
    }

    @Test func onlySongsTheOwnEngineWouldStreamWithNoHeadYet() {
        let wanted: [PreloadPlace: [Song]] = [.queue: [song("downloaded"), song("kept")], .page: [song("refused"), song("new")]]
        let plan = HeadPreloader.plan(
            wanted: wanted, allowance: .full, refused: ["refused"],
            streamURL: { $0.id == "downloaded" ? nil : stream($0.id) },
            hasHead: { $0.absoluteString.contains("id=kept") }
        )
        #expect(plan.map(\.song.id) == ["new"])
    }

    // MARK: The store

    @Test func aHeadIsKeptByItsSongAndQualityNotItsLogin() throws {
        let heads = store()
        let head = SongHeads.Head(bytes: Data(repeating: 7, count: 1000), total: 5000)
        heads.keep(head, for: stream("s1", salt: "one"))
        #expect(heads.has(stream("s1", salt: "two")))
        #expect(heads.head(for: stream("s1", salt: "three")) == head)
        // Another quality, another song: not this head.
        #expect(!heads.has(URL(string: "https://music.example/rest/stream?id=s1&maxBitRate=128&format=mp3")!))
        #expect(!heads.has(stream("s2")))
        #expect(SongHeads.name(for: stream("s1")) == "s1-raw")
        // Another account or server: its own folder.
        heads.use(profile: "profile-2")
        #expect(!heads.has(stream("s1")))
        // Signed out: nothing.
        heads.use(profile: nil)
        #expect(heads.head(for: stream("s1")) == nil)
        heads.use(profile: "profile-1")
        heads.discard(for: stream("s1"))
        #expect(!heads.has(stream("s1")))
        // The whole song is no head.
        heads.keep(SongHeads.Head(bytes: Data(count: 10), total: 10), for: stream("s3"))
        #expect(!heads.has(stream("s3")))
        heads.wipe()
    }

    @Test func theLeastRecentlyUsedGoFirstAndNoneOlderThanAWeek() throws {
        let clock = TestNow()
        let heads = store(limit: 3000, now: { clock.date })
        let bytes = Data(repeating: 1, count: 1000)
        heads.keep(.init(bytes: bytes, total: 9000), for: stream("a"))
        clock.date += 10
        heads.keep(.init(bytes: bytes, total: 9000), for: stream("b"))
        clock.date += 10
        // "a" used again: "b" is now the least recently used.
        #expect(heads.head(for: stream("a")) != nil)
        clock.date += 10
        heads.keep(.init(bytes: bytes, total: 9000), for: stream("c"))
        #expect(heads.has(stream("a")) && !heads.has(stream("b")) && heads.has(stream("c")))
        #expect(heads.diskUsage <= 3000)
        // Eight days on: too old to use.
        clock.date += 8 * 24 * 3600
        #expect(heads.head(for: stream("a")) == nil)
        #expect(!heads.has(stream("c")))
        heads.wipe()
        #expect(heads.diskUsage == 0)
    }

    // MARK: Playing from a head

    private let queue = DispatchQueue(label: "test.head-bytes")

    private func blob(_ count: Int) -> Data {
        var seed: UInt32 = 11
        return Data((0..<count).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(truncatingIfNeeded: seed >> 24)
        })
    }

    @Test func aStreamStartsFromItsHeadAndFetchesTheRestFromWhereItEnds() async throws {
        let heads = store()
        let blob = blob(400_000)
        heads.keep(.init(bytes: blob.prefix(100_000), total: Int64(blob.count)), for: stream("s1", salt: "old"))
        let connections = BlobConnections(queue: queue, blob: blob)
        // Nothing is sent before the head's bytes are read.
        connections.chunkDelay = 0.05
        let bytes = SongBytes(
            url: stream("s1", salt: "new"), connections: connections,
            retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads
        )
        #expect(bytes.headLength == 100_000)
        #expect(bytes.totalLength == Int64(blob.count))
        #expect(Data(try await bytes.readFully(at: 0, count: 100_000)) == blob.prefix(100_000))
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        // One request, from the head's end.
        #expect(queue.sync { connections.starts } == [100_000])
        bytes.close()
        heads.wipe()
    }

    @Test func aHeadThatDoesntMatchTheServerIsThrownAway() async throws {
        let heads = store()
        let blob = blob(300_000)
        // The file changed on the server: another length.
        heads.keep(.init(bytes: Data(repeating: 9, count: 50_000), total: 350_000), for: stream("s1"))
        let connections = BlobConnections(queue: queue, blob: blob)
        let bytes = SongBytes(
            url: stream("s1"), connections: connections,
            retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads
        )
        #expect(bytes.headLength == 50_000)
        do {
            _ = try await bytes.readFully(at: 0, count: 300_000)
            Issue.record("A stale head was played on")
        } catch let trouble as SongBytes.Trouble {
            #expect(trouble == .staleHead)
        }
        #expect(PlayTrouble(SongBytes.Trouble.staleHead).isStaleHead)
        #expect(!heads.has(stream("s1")))
        bytes.close()
        // The song again: no head, today's way.
        let fresh = SongBytes(
            url: stream("s1"), connections: connections,
            retry: FeedRetry(waits: [0.01], window: 5, timeout: 30), queue: queue, heads: heads
        )
        #expect(fresh.headLength == 0)
        #expect(Data(try await fresh.readFully(at: 0, count: blob.count)) == blob)
        fresh.close()
        heads.wipe()
    }
}

private final class TestNow: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
}
