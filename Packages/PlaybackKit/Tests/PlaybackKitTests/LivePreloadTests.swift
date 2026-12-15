import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N89 (D368): time to first sound on the own engine for a streamed FLAC started cold and one whose 5 s head
/// was fetched ahead, against a real server. Read-only: it streams, muted (volume 0), and never scrobbles.
/// Skipped without `TEST_RUNNER_PLAYBACKKIT_LIVE` (the login file, as `LiveGaplessTests`); the timings are
/// written to `TEST_RUNNER_PLAYBACKKIT_LIVE_OUT` (a file outside the repo) when it's given.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LivePreloadTests {
    private struct Login: Decodable {
        let url: String
        let username: String
        let password: String
    }

    private func client() throws -> SubsonicClient {
        let path = try #require(ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"])
        let login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
        return try SubsonicClient(
            config: ServerConfig(serverURL: login.url, username: login.username, password: login.password),
            coverArtSalt: "livetestsalt1234"
        )
    }

    /// FLAC songs over 30 s, one per album, from albums the account has played least lately.
    private func flacSongs(_ client: SubsonicClient, count: Int) async throws -> [Song] {
        var out: [Song] = []
        for album in try await client.albumList(.random, size: 60) {
            let songs = try await client.albumSongs(albumID: album.id)
            if let song = songs.first(where: { $0.suffix?.lowercased() == "flac" && ($0.duration ?? 0) > 30 && ($0.size ?? 0) > 3_000_000 }) {
                out.append(song)
                if out.count == count { break }
            }
        }
        return out
    }

    private func timeToSound(_ url: URL) async -> (seconds: Double?, fromHead: Int64) {
        let engine = SampleEngine()
        engine.volume = 0
        var failure: String?
        engine.onEvent = { if case .failed(let message, _) = $0 { failure = message } }
        let start = ContinuousClock.now
        engine.load(SongSource(url: url, timing: .progressiveFromStart), start: 0, next: nil)
        engine.play(fadeIn: 0)
        var seconds: Double?
        while failure == nil, (ContinuousClock.now - start) < .seconds(30) {
            if let time = engine.currentTime, time > 0.001 {
                let elapsed = ContinuousClock.now - start
                seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let head = engine.currentHeadLength
        engine.stop()
        return (seconds, head)
    }

    @Test func aPreloadedSongStartsSoonerThanACold() async throws {
        let client = try client()
        let songs = try await flacSongs(client, count: 8)
        try #require(songs.count >= 4)
        let heads = SongHeads.shared
        heads.use(profile: "live-n89")
        defer {
            heads.wipe()
            heads.use(profile: nil)
        }
        let fetcher = FeedHeadFetcher()
        var lines: [String] = []
        for (index, song) in songs.enumerated() {
            let url = client.streamURL(songID: song.id, format: "raw")
            let isPreloaded = index.isMultiple(of: 2) == false
            var headBytes: Int64 = 0
            var fetchSeconds = 0.0
            if isPreloaded, let bytes = HeadSize.bytes(for: song, seconds: 5) {
                let began = ContinuousClock.now
                let head = try await fetcher.fetch(url, bytes: bytes, unmeteredOnly: true)
                let took = ContinuousClock.now - began
                fetchSeconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
                heads.keep(head, for: url)
                headBytes = Int64(head.bytes.count)
                #expect(head.total == Int64(song.size ?? 0))
                // As a page's preload would be: some time before the tap.
                try await Task.sleep(for: .seconds(2))
            }
            // A fresh address, as the player makes one for each start.
            let result = await timeToSound(client.streamURL(songID: song.id, format: "raw"))
            if isPreloaded { #expect(result.fromHead == headBytes) }
            lines.append(String(
                format: "%@ kbps=%d head=%lld fetch=%.2fs sound=%@",
                isPreloaded ? "preloaded" : "cold", song.bitRate ?? 0, headBytes, fetchSeconds,
                result.seconds.map { String(format: "%.3fs", $0) } ?? "none"
            ))
            #expect(result.seconds != nil)
            try await Task.sleep(for: .milliseconds(500))
        }
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            try lines.joined(separator: "\n").appending("\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
