import Foundation
import SubsonicKit
import Testing
@testable import PlaybackKit

/// N97: the whole player (`PlayerModel` on the app's own engine) against a real server, muted: what the library holds,
/// untouched, and each format the Mobile Quality setting offers. **Read-only:** every call but the few that read is
/// answered here, so no play, queue or star reaches the server. Skipped without `TEST_RUNNER_PLAYBACKKIT_LIVE`, as
/// `LiveGaplessTests`; its lines go to the file `TEST_RUNNER_PLAYBACKKIT_LIVE_OUT` names, if given.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"] != nil))
struct LivePlayerTests {
    private struct Login: Decodable {
        let url: String
        let username: String
        let password: String
    }

    /// Lets only reads through.
    private struct ReadOnly: HTTPTransport {
        static let reads: Set<String> = ["getAlbumList2", "getAlbum", "getOpenSubsonicExtensions"]
        let real = URLSessionTransport()

        func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            guard Self.reads.contains(url.deletingPathExtension().lastPathComponent) else {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8), response)
            }
            return try await real.get(url, timeout: timeout)
        }
    }

    private func client() throws -> SubsonicClient {
        let path = try #require(ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE"])
        let login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
        return try SubsonicClient(
            config: ServerConfig(serverURL: login.url, username: login.username, password: login.password),
            coverArtSalt: "livetestsalt1234", transport: ReadOnly()
        )
    }

    /// A song over 30 s of each of `suffixes`: random albums, then every album (M4As are few).
    private func songs(_ client: SubsonicClient, _ suffixes: [String]) async throws -> [String: Song] {
        var found: [String: Song] = [:]
        var offset = -500
        while found.count < suffixes.count {
            // First 100 random albums, then all of them, page by page.
            let albums = offset < 0
                ? try await client.albumList(.random, size: 100)
                : try await client.albumList(.alphabeticalByName, size: 500, offset: offset)
            if albums.isEmpty { break }
            offset += 500
            for album in albums {
                for song in try await client.albumSongs(albumID: album.id) where (song.duration ?? 0) > 30 {
                    if let suffix = song.suffix?.lowercased(), suffixes.contains(suffix), found[suffix] == nil { found[suffix] = song }
                }
                if found.count == suffixes.count { break }
            }
        }
        return found
    }

    @Test func thePlayerPlaysWhatTheLibraryHoldsAndEachQuality() async throws {
        let client = try client()
        let found = try await songs(client, ["flac", "mp3", "m4a"])
        #expect(found.count == 3)
        let defaults = try #require(UserDefaults(suiteName: "n97.live.\(UUID().uuidString)"))
        let player = PlayerModel(
            defaults: defaults,
            queueFile: FileManager.default.temporaryDirectory.appending(path: "n97-live-\(UUID().uuidString)/queue.json")
        )
        player.setVolume(0)
        var failures: [SongFailure] = []
        player.onSongFailed = { failures.append($0) }
        player.connect(client: client, profileID: "live", checksServerQueue: false)
        var lines: [String] = []

        /// Played from the start for 3 s of the song, then 1 s after a seek to its middle.
        func plays(_ song: Song, _ what: String) async {
            let clock = ContinuousClock()
            let start = clock.now
            player.playInOrder([song])
            let sounded = await eventually(.seconds(40)) { !failures.isEmpty || (player.isPlaying && !player.isLoading && (player.playbackTime) > 3) }
            let first = (clock.now - start) / .seconds(1)
            let middle = Double(song.duration ?? 60) / 2
            player.seek(to: middle)
            let sought = await eventually(.seconds(40)) {
                !failures.isEmpty || (player.isPlaying && !player.isLoading && player.playbackTime > middle + 1 && player.playbackTime < middle + 20)
            }
            #expect(sounded && sought && failures.isEmpty, "\(what)")
            lines.append("\(what): \(failures.isEmpty && sounded ? String(format: "3 s played after %.1f s", first) : "didn't play"), seek \(sought && failures.isEmpty ? "played" : "failed")")
        }

        for suffix in ["flac", "mp3", "m4a"] {
            if let song = found[suffix] { await plays(song, "\(suffix) untouched") }
        }
        // Mobile Quality at 128 kbps, on mobile data, in each format the setting offers.
        defaults.set(true, forKey: TranscodingSettings.enabledKey)
        defaults.set(128, forKey: TranscodingSettings.mobileBitRateKey)
        player.isOnMobileData = { true }
        let song = try #require(found["flac"])
        for format in TranscodingSettings.formats {
            defaults.set(format, forKey: TranscodingSettings.formatKey)
            await plays(song, "Mobile Quality 128 kbps, format \(format)")
        }
        player.stop()
        for line in lines { print("LivePlayerTests: \(line)") }
        if let out = ProcessInfo.processInfo.environment["PLAYBACKKIT_LIVE_OUT"] {
            try (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
