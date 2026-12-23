import AVFoundation
import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N98 (D383): two of the server's fragmented M4As (found by their first bytes) asked untouched,
/// as the player does: the own engine finds them fragmented at the open and asks the server's transcode
/// (MP3 320) where they stood; time to sound, then a seek to the middle (by `timeOffset`) and where it landed. Nothing
/// may fail. Read-only: it streams, muted (volume 0), and never scrobbles. Skipped without
/// `TEST_RUNNER_PLAYBACKKIT_LIVE` (the login file); the numbers go to `TEST_RUNNER_PLAYBACKKIT_LIVE_OUT` (a file
/// outside the repo) when it's given.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LiveFragmentedTests {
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

    /// Whether the song's first megabyte shows a fragmented MP4 (its `moov`, with the cover, runs to 564 KB here).
    private func isFragmented(_ client: SubsonicClient, _ song: Song) async throws -> Bool {
        var request = URLRequest(url: client.streamURL(songID: song.id, format: "raw"))
        request.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
              let total = (http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last).flatMap({ Int64($0) })
        else { return false }
        return HeadLayout.read(data, total: total, container: .mp4).isFragmented
    }

    /// `count` fragmented M4As, from every album (the server lists neither their length nor their bit rate).
    private func fragmentedSongs(_ client: SubsonicClient, count: Int) async throws -> [Song] {
        var out: [Song] = []
        var albums: [Album] = []
        for offset in stride(from: 0, to: 5000, by: 500) {
            let page = try await client.albumList(.alphabeticalByName, size: 500, offset: offset)
            albums += page
            if page.count < 500 { break }
        }
        var seen: Set<String> = []
        for album in albums where seen.insert(album.id).inserted {
            for song in try await client.albumSongs(albumID: album.id)
            // N96's survey: the fragmented ones list no bit rate.
            where song.suffix?.lowercased() == "m4a" && (song.bitRate ?? 0) == 0 {
                if try await isFragmented(client, song) {
                    out.append(song)
                    break
                }
            }
            if out.count == count { break }
        }
        return out
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    @Test func aFragmentedM4APlaysAsATranscodeOnTheOwnEngineAndSeeks() async throws {
        let client = try client()
        TranscodeOffsets.shared.note(client)
        let takesOffsets = try await client.supportsTranscodeOffset()
        let songs = try await fragmentedSongs(client, count: 2)
        #expect(songs.count == 2)
        let settings = UserDefaults(suiteName: "n98.live")!
        let clock = ContinuousClock()
        var lines: [String] = []
        for song in songs {
            let engine = SampleEngine()
            engine.volume = 0
            engine.standIn = { source, _ in TranscodeFallback.source(for: source, defaults: settings) }
            var trouble: String?
            var durations: [TimeInterval] = []
            engine.onEvent = {
                switch $0 {
                case .failed(let message, _): trouble = message
                case .duration(let seconds): durations.append(seconds)
                default: break
                }
            }
            let source = SongSource(
                url: client.streamURL(songID: song.id, format: "raw"), kind: .untouched(suffix: song.suffix, contentType: song.contentType)
            )
            var start = clock.now
            engine.load(source, start: 0, next: nil)
            engine.play()
            var toSound: Double?
            while trouble == nil, clock.now - start < .seconds(30) {
                if engine.isSoundingNow, let time = engine.currentTime, time > 0.001 {
                    toSound = seconds(clock.now - start)
                    break
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(trouble == nil)
            #expect(toSound != nil)
            #expect(TranscodeOnlySongs.shared.contains(source.url))

            // Its length as the engine has it (the server's `X-Content-Duration`; the listing has none).
            let known = durations.last ?? 0
            let target = known > 120 ? (known / 2).rounded() : 60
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
            engine.stop()
            lines.append(String(
                format: "fragmented M4A %.1f MB, listed %@, length on the engine %@, transcodeOffset %@: %@ to sound (given back, asked as MP3 320); seek to %.0f s: %@ to sound, landed %@",
                Double(song.size ?? 0) / 1e6, song.duration.map { "\($0) s" } ?? "none",
                known > 0 ? String(format: "%.1f s", known) : "none", takesOffsets ? "listed" : "not listed",
                toSound.map { String(format: "%.2f s", $0) } ?? "no sound", target,
                toSoundAfterSeek.map { String(format: "%.2f s", $0) } ?? "no sound",
                landed.map { String(format: "%.3f s", $0) } ?? "nowhere"
            ))
        }
        write(lines)
    }

    private func write(_ lines: [String]) {
        for line in lines { print("LiveFragmentedTests: \(line)") }
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            let previous = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
            try? (previous + lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }

    /// N99 (D384): one of them downloaded (`download`, the original file, as the app's downloads store it) to a
    /// folder of its own, played from the file on the engine (nothing given back), its
    /// length the file's own, a seek to the middle landing there; the file deleted after.
    @Test func aDownloadedFragmentedM4APlaysFromTheFileAndSeeks() async throws {
        let client = try client()
        let song = try #require(try await fragmentedSongs(client, count: 1).first)
        let folder = FileManager.default.temporaryDirectory.appending(path: "n99-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = ContinuousClock()
        var start = clock.now
        let (data, response) = try await URLSession.shared.data(from: client.downloadURL(songID: song.id))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let fetched = seconds(clock.now - start)
        let file = folder.appending(path: "song.m4a")
        try data.write(to: file)

        // Opened as the engine opens it: the file reading's own count.
        start = clock.now
        let picked = try await PickedSong(bytes: SongBytes(url: file), named: nil).picked()
        let opened = try #require(picked as? FragmentedFileSong)
        let format = try await opened.open()
        let toOpen = seconds(clock.now - start)
        // The system's own reading of the file: the same, or (FLAC) its last block counted whole.
        let systemFrames = try AVAudioFile(forReading: file).length
        let reading = try await opened.file()
        #expect(format.frameCount <= systemFrames && systemFrames - format.frameCount < reading.framesPerPacket)
        // Decoded to its end from a little before it: the last frame is the length's.
        let tail = try await opened.makeReader()
        try await tail.seek(to: max(0, format.frameCount - 3 * reading.framesPerPacket))
        var last: Int64 = 0
        while let piece = try await tail.read() { last = piece.frame + Int64(piece.count) }
        #expect(last == format.frameCount)

        let settings = UserDefaults(suiteName: "n99.live")!
        let engine = SampleEngine()
        engine.volume = 0
        engine.standIn = { source, _ in TranscodeFallback.source(for: source, defaults: settings) }
        var trouble: String?
        var durations: [TimeInterval] = []
        engine.onEvent = {
            switch $0 {
            case .failed(let message, _): trouble = message
            case .duration(let seconds): durations.append(seconds)
            default: break
            }
        }
        start = clock.now
        engine.load(SongSource(url: file, kind: .file), start: 0, next: nil)
        engine.play()
        var toSound: Double?
        while trouble == nil, clock.now - start < .seconds(15) {
            if engine.isSoundingNow, let time = engine.currentTime, time > 0.001 {
                toSound = seconds(clock.now - start)
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(trouble == nil && toSound != nil)
        #expect(durations.last == format.duration && format.duration > 30)

        let target = (format.duration / 2).rounded()
        start = clock.now
        engine.seek(to: target)
        var toSoundAfterSeek: Double?
        var landed: TimeInterval?
        while trouble == nil, clock.now - start < .seconds(15) {
            if engine.isSoundingNow, let time = engine.currentTime, time > target + 0.001 {
                toSoundAfterSeek = seconds(clock.now - start)
                landed = time
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(trouble == nil)
        #expect(landed.map { abs($0 - target) < 0.5 } == true)
        engine.stop()
        write([String(
            format: "downloaded fragmented M4A (%@) %.1f MB (fetched in %.1f s), listed %@: opened in %.3f s, length %.3f s (%lld frames; the system's reading %lld), %@ to sound; seek to %.0f s: %@ to sound, landed %@",
            ToolboxSong.code(OSStatus(bitPattern: reading.input.mFormatID)), Double(data.count) / 1e6, fetched, song.duration.map { "\($0) s" } ?? "none", toOpen, format.duration,
            format.frameCount, systemFrames, toSound.map { String(format: "%.2f s", $0) } ?? "no sound", target,
            toSoundAfterSeek.map { String(format: "%.2f s", $0) } ?? "no sound", landed.map { String(format: "%.3f s", $0) } ?? "nowhere"
        )])
    }

    /// N97 (D413): a quality limit with Format "Original": the server sends the fragmented original (it lists no bit
    /// rate), which is then asked for as MP3 at the same limit.
    @Test func withALimitAndNoFormatItPlaysConverted() async throws {
        let client = try client()
        let song = try #require(try await fragmentedSongs(client, count: 1).first)
        let engine = SampleEngine()
        engine.volume = 0
        let settings = UserDefaults(suiteName: "n97.live.\(UUID().uuidString)")!
        var stoodIn: [SongSource] = []
        engine.standIn = { source, _ in
            let other = TranscodeFallback.source(for: source, defaults: settings)
            if let other { stoodIn.append(other) }
            return other
        }
        var trouble: String?
        engine.onEvent = { if case .failed(let message, _) = $0 { trouble = message } }
        engine.load(
            SongSource(
                url: client.streamURL(songID: song.id, maxBitRate: 192, format: nil),
                kind: .transcoded(format: nil, listedDuration: song.duration.map { TimeInterval($0) }), originalSuffix: song.suffix
            ), start: 0, next: nil
        )
        engine.play()
        #expect(await eventually(.seconds(40)) { trouble != nil || (engine.isSoundingNow && (engine.currentTime ?? 0) > 2) })
        #expect(trouble == nil)
        #expect(stoodIn.count == 1 && stoodIn.first?.kind == .transcoded(format: "mp3", listedDuration: song.duration.map { TimeInterval($0) }))
        engine.stop()
    }
}
