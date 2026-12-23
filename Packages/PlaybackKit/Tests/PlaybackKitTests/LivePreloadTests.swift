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

    /// N96: songs of `suffix` with a listed bit rate (a fragmented M4A has none), one per album, from random albums,
    /// then every album, page by page (M4As are few).
    private func songs(_ client: SubsonicClient, suffix: String, count: Int) async throws -> [Song] {
        var out: [Song] = []
        var albums = try await client.albumList(.random, size: 100)
        for offset in stride(from: 0, to: 5000, by: 500) {
            let page = try await client.albumList(.alphabeticalByName, size: 500, offset: offset)
            albums += page
            if page.count < 500 { break }
        }
        var seen: Set<String> = []
        for album in albums where seen.insert(album.id).inserted {
            let songs = try await client.albumSongs(albumID: album.id)
            if let song = songs.first(where: {
                $0.suffix?.lowercased() == suffix && ($0.duration ?? 0) > 30 && ($0.bitRate ?? 0) > 0 && ($0.size ?? 0) > 2_000_000
            }) {
                out.append(song)
                if out.count == count { break }
            }
        }
        return out
    }

    private func timeToSound(_ url: URL, song: Song? = nil) async -> (seconds: Double?, fromHead: Int64) {
        let engine = SampleEngine()
        engine.volume = 0
        var failure: String?
        engine.onEvent = { if case .failed(let message, _) = $0 { failure = message } }
        engine.standIn = { _, _ in
            failure = "given back"
            return nil
        }
        let start = ContinuousClock.now
        let source = song.map { SongSource(url: url, kind: .untouched(suffix: $0.suffix, contentType: $0.contentType)) }
        engine.load(source ?? SongSource(url: url), start: 0, next: nil)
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
            if isPreloaded, let plan = HeadSize.plan(for: song, seconds: 5) {
                let began = ContinuousClock.now
                let head = try await fetcher.fetch(url, plan: plan, unmeteredOnly: true)
                let took = ContinuousClock.now - began
                fetchSeconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
                heads.keep(head, for: url)
                headBytes = head.length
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

    /// N96: the same for MP3s and M4As: cold, then started from a head (its parts as the preloader fetches them).
    @Test(arguments: ["mp3", "m4a"])
    func aPreloadedMP3OrM4AStartsSooner(suffix: String) async throws {
        let client = try client()
        let songs = try await songs(client, suffix: suffix, count: 6)
        try #require(songs.count >= 4)
        let heads = SongHeads.shared
        heads.use(profile: "live-n96")
        defer {
            heads.wipe()
            heads.use(profile: nil)
        }
        let fetcher = FeedHeadFetcher()
        var lines: [String] = []
        for (index, song) in songs.enumerated() {
            let url = client.streamURL(songID: song.id, format: "raw")
            let isPreloaded = index.isMultiple(of: 2) == false
            var parts = "-"
            var headBytes: Int64 = 0
            var fetchSeconds = 0.0
            if isPreloaded {
                let plan = try #require(HeadSize.plan(for: song, seconds: 5))
                let began = ContinuousClock.now
                let head = try await fetcher.fetch(url, plan: plan, unmeteredOnly: true)
                let took = ContinuousClock.now - began
                fetchSeconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
                heads.keep(head, for: url)
                #expect(heads.has(url))
                headBytes = head.length
                parts = head.parts.map { "\($0.offset)+\($0.bytes.count)" }.joined(separator: ",")
                #expect(head.total == Int64(song.size ?? 0))
                try await Task.sleep(for: .seconds(2))
            }
            let result = await timeToSound(client.streamURL(songID: song.id, format: "raw"), song: song)
            if isPreloaded { #expect(result.fromHead == headBytes) }
            lines.append(String(
                format: "%@ %@ kbps=%d size=%d head=%@ fetch=%.2fs sound=%@",
                suffix, isPreloaded ? "preloaded" : "cold", song.bitRate ?? 0, song.size ?? 0, parts, fetchSeconds,
                result.seconds.map { String(format: "%.3fs", $0) } ?? "none"
            ))
            #expect(result.seconds != nil)
            try await Task.sleep(for: .milliseconds(500))
        }
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            let previous = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
            try (previous + lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
