import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N92: songs of the formats the own engine took over, streamed untouched from a real server and started cold
/// on it, timed to first sound. Read-only: it streams, muted (volume 0), and never scrobbles. Skipped without
/// `TEST_RUNNER_PLAYBACKKIT_LIVE` (the login file, as `LivePreloadTests`); the timings are written to
/// `TEST_RUNNER_PLAYBACKKIT_LIVE_OUT` (a file outside the repo) when it's given.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LiveFormatsTests {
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

    /// Songs over 30 s of `suffix`, one per album, from random albums, then every album (M4As are few).
    private func songs(_ client: SubsonicClient, suffix: String, count: Int) async throws -> [Song] {
        var out: [Song] = []
        var albums = try await client.albumList(.random, size: 100)
        albums += try await client.albumList(.alphabeticalByName, size: 500)
        var seen: Set<String> = []
        for album in albums where seen.insert(album.id).inserted {
            let songs = try await client.albumSongs(albumID: album.id)
            if let song = songs.first(where: { $0.suffix?.lowercased() == suffix && ($0.duration ?? 0) > 30 }) {
                out.append(song)
                if out.count == count { break }
            }
        }
        return out
    }

    /// Seconds to first sound, or nil (with why) when the song failed or was given back.
    private func timeToSound(_ source: SongSource) async -> (seconds: Double?, trouble: String?) {
        let engine = SampleEngine()
        engine.volume = 0
        var trouble: String?
        engine.onEvent = { if case .failed(let message, _) = $0 { trouble = message } }
        engine.standIn = { _, _ in
            trouble = "given back"
            return nil
        }
        let start = ContinuousClock.now
        engine.load(source, start: 0, next: nil)
        engine.play(fadeIn: 0)
        var seconds: Double?
        while trouble == nil, (ContinuousClock.now - start) < .seconds(30) {
            if let time = engine.currentTime, time > 0.001 {
                let elapsed = ContinuousClock.now - start
                seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        engine.stop()
        return (seconds, trouble)
    }

    @Test(arguments: ["mp3", "m4a"])
    func aStreamedSongStartsOnTheOwnEngine(suffix: String) async throws {
        let client = try client()
        let songs = try await songs(client, suffix: suffix, count: 3)
        try #require(!songs.isEmpty)
        var lines: [String] = []
        for song in songs {
            let source = SongSource(
                url: client.streamURL(songID: song.id, format: "raw"), kind: .untouched(suffix: song.suffix, contentType: song.contentType)
            )
            #expect(source.namedContainer != nil)
            let result = await timeToSound(source)
            #expect(result.trouble == nil)
            #expect(result.seconds != nil)
            lines.append(String(
                format: "%@ %.0f kbit/s %.2f MB: %@", suffix, Double(song.bitRate ?? 0), Double(song.size ?? 0) / 1e6,
                result.seconds.map { String(format: "%.2f s to sound", $0) } ?? (result.trouble ?? "no sound")
            ))
        }
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            let previous = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
            try (previous + lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
