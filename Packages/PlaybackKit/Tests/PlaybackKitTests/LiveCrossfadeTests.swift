import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// Measures a crossfade against a real server (C19, N95). Read-only: it streams and never scrobbles. Skipped without
/// `TEST_RUNNER_PLAYBACKKIT_LIVE`, as `LiveGaplessTests`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LiveCrossfadeTests {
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

    /// N95: a 6 s crossfade between two streamed FLACs on Navinx's own engine (muted), mixed into its one renderer:
    /// `.advanced` comes as the overlap starts (6 s before the first song's end, the second song's clock at 0),
    /// the overlap is over 6 s later, and nothing fails. Numbers to `PLAYBACKKIT_LIVE_OUT` when named.
    @Test func theOwnEngineCrossfadesTwoFLACs() async throws {
        let client = try client()
        var found: [Song] = []
        var albums = Set<String>()
        for album in try await client.albumList(.random, size: 60) where found.count < 2 {
            guard let song = try await client.albumSongs(albumID: album.id)
                .first(where: { $0.suffix?.lowercased() == "flac" && ($0.duration ?? 0) > 40 }),
                  albums.insert(album.id).inserted else { continue }
            found.append(song)
        }
        try #require(found.count == 2, "two FLACs over 40 s on two albums not found")
        func source(_ song: Song) -> SongSource {
            SongSource(
                url: client.streamURL(songID: song.id), kind: .untouched(suffix: song.suffix, contentType: song.contentType)
            )
        }
        let engine = SampleEngine()
        engine.volume = 0
        let clock = ContinuousClock()
        var durations: [TimeInterval] = []
        var failure: String?
        var stalls = 0
        var advanced: (place: TimeInterval, cameIn: TimeInterval, at: ContinuousClock.Instant)?
        var flushesBefore = 0
        engine.onEvent = { [unowned engine] event in
            switch event {
            case .duration(let seconds): durations.append(seconds)
            case .failed(let message, _): failure = message
            case .buffering(true): stalls += 1
            case .advanced:
                let place = engine.currentTime ?? -1
                advanced = (place, engine.timelineTime - place, clock.now)
                flushesBefore = engine.systemFlushCount
            default: break
            }
        }
        let listed = TimeInterval(found[0].duration ?? 0)
        let lead: TimeInterval = 15
        engine.load(source(found[0]), start: listed - lead, next: nil)
        engine.setNext(source(found[1]), crossfade: Crossfade(length: 6, listedDuration: listed))
        engine.play()
        #expect(await eventually(.seconds(30)) { engine.isSoundingNow || failure != nil })
        let started = clock.now
        // The first song's place at the timeline's 0.
        let origin = (engine.currentTime ?? 0) - engine.timelineTime
        #expect(await eventually(.seconds(40)) { advanced != nil || failure != nil })
        #expect(failure == nil)
        let real = try #require(durations.first)
        let came = try #require(advanced)
        // The overlap's start on the timeline: the first song's real end less 6 s, counted from where it started.
        let expectedIn = real - 6 - origin
        #expect(abs(came.cameIn - expectedIn) < 0.01, "came in at \(came.cameIn) s, \(expectedIn) expected")
        #expect(came.place < 0.5)
        #expect(engine.isOverlapping)
        #expect(await eventually(.seconds(15)) { !engine.isOverlapping || failure != nil })
        let overlapWall = (clock.now - came.at) / .seconds(1)
        #expect(failure == nil)
        #expect(durations.count == 2)
        let wall = (came.at - started) / .seconds(1)
        // Inside the overlap only a wait for audio (a restart from the playhead) ends it early; with none it lasts 6 s.
        let flushesInside = engine.systemFlushCount - flushesBefore
        if flushesInside == 0 { #expect(overlapWall > 5) }
        engine.stop()
        let line = "own engine crossfade 6 s, two FLACs: .advanced \(String(format: "%.3f", came.cameIn)) s in on the timeline "
            + "(\(String(format: "%.3f", expectedIn)) expected), the new song's clock at \(String(format: "%.3f", came.place)) s when told, "
            + "\(String(format: "%.2f", wall)) wall s after the start, overlap over \(String(format: "%.2f", overlapWall)) s later; "
            + "\(stalls) waits for audio, \(engine.systemFlushCount) restarts from the playhead (\(flushesInside) inside the overlap); durations \(durations)\n"
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            try line.write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
