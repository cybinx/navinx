import AVFoundation
import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// The real engine at another speed (C18, D87), against a real server. Read-only: it streams, and
/// never scrobbles. Skipped without the login file named by `TEST_RUNNER_PLAYBACKKIT_LIVE`, as
/// `LiveGaplessTests`. It measures the player's timing only: how the pitch sounds needs ears.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LiveSpeedTests {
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

    /// N93: a streamed FLAC on Navinx's own engine at 1.5×, started cold: the song's clock moves 1.5 s a
    /// wall second with the pitch kept, and still after "Preserve pitch" is switched off.
    @Test func theOwnEngineAtOneAndAHalf() async throws {
        let client = try client()
        var song: Song?
        for album in try await client.albumList(.random, size: 60) where song == nil {
            song = try await client.albumSongs(albumID: album.id)
                .first { $0.suffix?.lowercased() == "flac" && ($0.duration ?? 0) > 60 }
        }
        let flac = try #require(song, "no FLAC over a minute found")
        let rate = 1.5
        let engine = SampleEngine()
        engine.volume = 0
        engine.setRate(Float(rate), preservesPitch: true)
        let clock = ContinuousClock()
        // Song seconds and wall seconds between position reports with no wait for audio between them (a stall
        // under a loaded Mac isn't the speed's), summed.
        var songSeconds = 0.0, wallSeconds = 0.0, spans = 0, stalls = 0
        var last: (at: ContinuousClock.Instant, position: TimeInterval)?
        var failure: String?
        engine.onEvent = { event in
            switch event {
            case .buffering(true):
                last = nil
                stalls += 1
            case .failed(let message, _): failure = message
            case .position(let seconds) where seconds > 0:
                let now = clock.now
                if let last {
                    songSeconds += seconds - last.position
                    wallSeconds += (now - last.at) / .seconds(1)
                    spans += 1
                }
                last = (now, seconds)
            default: break
            }
        }
        engine.load(SongSource(url: client.streamURL(songID: flac.id)), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(30)) { spans > 24 || failure != nil })
        #expect(failure == nil)
        #expect(engine.clockRate == Float(rate))
        #expect(engine.outputPitchAlgorithm == .spectral)
        let speed = songSeconds / wallSeconds
        #expect(abs(speed - rate) < 0.15, "\(speed) song seconds a second over \(spans) spans, \(stalls) waits")

        // "Preserve pitch" off while playing: the mode changes and the clock goes on at 1.5×.
        engine.setRate(Float(rate), preservesPitch: false)
        #expect(engine.outputPitchAlgorithm == .varispeed)
        songSeconds = 0
        wallSeconds = 0
        spans = 0
        last = nil
        #expect(await eventually(.seconds(20)) { spans > 16 || failure != nil })
        let speedAfter = songSeconds / wallSeconds
        #expect(abs(speedAfter - rate) < 0.15, "after the pitch change \(speedAfter) over \(spans) spans, \(stalls) waits")
        #expect(failure == nil)
        engine.stop()
        // The numbers, to a file outside the repo when one is named (as `LivePreloadTests`).
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            try "own engine at \(rate)×: \(speed) song s/s with the pitch kept, \(speedAfter) after it follows the speed; \(stalls) waits for audio\n"
                .write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
