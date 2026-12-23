import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N94: a song the server transcodes (MP3, AAC, Opus at 128 kbps, as Mobile Quality asks) played on the own engine:
/// time to sound, a seek to 15 s before its end (by `timeOffset` where the server lists `transcodeOffset`), and
/// the exact length once read to the end. Read-only: it streams, muted (volume 0), and never scrobbles. Skipped
/// without `TEST_RUNNER_PLAYBACKKIT_LIVE` (the login file); the numbers go to `TEST_RUNNER_PLAYBACKKIT_LIVE_OUT`
/// (a file outside the repo) when it's given.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LiveTranscodeOwnEngineTests {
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

    /// A song over a minute long, from random albums.
    private func song(_ client: SubsonicClient) async throws -> Song {
        for album in try await client.albumList(.random, size: 30) {
            if let song = try await client.albumSongs(albumID: album.id).first(where: { ($0.duration ?? 0) > 60 }) { return song }
        }
        throw CancellationError()
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test(arguments: ["mp3", "aac", "opus"])
    func aTranscodePlaysSeeksAndSettlesOnTheOwnEngine(format: String) async throws {
        let client = try client()
        TranscodeOffsets.shared.note(client)
        let takesOffsets = try await client.supportsTranscodeOffset()
        let song = try await song(client)
        let listed = TimeInterval(song.duration ?? 0)
        let source = SongSource(
            url: client.streamURL(songID: song.id, maxBitRate: 128, format: format), kind: .transcoded(format: format, listedDuration: listed)
        )
        let engine = SampleEngine()
        engine.volume = 0
        var trouble: String?
        var durations: [TimeInterval] = []
        engine.onEvent = {
            switch $0 {
            case .failed(let message, _): trouble = message
            case .duration(let seconds): durations.append(seconds)
            default: break
            }
        }
        engine.standIn = { _, _ in
            trouble = "given back"
            return nil
        }
        let clock = ContinuousClock()

        // From its start.
        var start = clock.now
        engine.load(source, start: 0, next: nil)
        engine.play(fadeIn: 0)
        var toSound: Double?
        while trouble == nil, clock.now - start < .seconds(30) {
            if let time = engine.currentTime, time > 0.001 {
                toSound = seconds(clock.now - start)
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(trouble == nil)
        #expect(toSound != nil)

        // 15 s before its end.
        let target = max(0, listed - 15)
        start = clock.now
        engine.seek(to: target)
        var toSoundAfterSeek: Double?
        var landed: TimeInterval?
        while trouble == nil, clock.now - start < .seconds(30) {
            if engine.isSoundingNow, let time = engine.currentTime, time > target + 0.001 {
                toSoundAfterSeek = seconds(clock.now - start)
                landed = time
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(trouble == nil)
        #expect(landed.map { abs($0 - target) < 0.5 } == true)

        // The exact length, once the rest has been read.
        start = clock.now
        while clock.now - start < .seconds(15), !durations.contains(where: { abs($0 - listed) > 0.0005 && $0 > 0 }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let exact = durations.last { abs($0 - listed) > 0.0005 }
        engine.stop()

        let line = String(
            format: "%@ 128 kbit/s, transcodeOffset %@: %@ to sound; seek to %.0f s: %@ to sound, landed %@; listed %.0f s, exact %@",
            format, takesOffsets ? "listed" : "not listed",
            toSound.map { String(format: "%.2f s", $0) } ?? "no sound", target,
            toSoundAfterSeek.map { String(format: "%.2f s", $0) } ?? "no sound",
            landed.map { String(format: "%.3f s", $0) } ?? "nowhere", listed, exact.map { String(format: "%.3f s", $0) } ?? "not yet"
        )
        print("LiveTranscodeOwnEngineTests: \(line)")
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            let previous = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
            try (previous + line + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
