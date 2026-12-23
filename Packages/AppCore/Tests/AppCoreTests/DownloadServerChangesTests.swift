@testable import AppCore
import Foundation
import Lyrics
import PlaybackKit
import SubsonicKit
import Synchronization
import Testing

/// N126: downloads while the server's files change under them (replaced, gone, away for a while).

/// The server's files by song ID; a song without one is refused as Navidrome refuses it (its error in the
/// song's place).
private final class FakeFiles: DownloadTransport {
    struct File {
        var bytes: Int
        /// What the answer said its length is; nil: nothing.
        var length: Int?
    }

    private let files: Mutex<[String: File]>
    private let asked = Mutex<[String]>([])
    private let failure: Mutex<any Error> = Mutex(DownloadError.notAudio("data not found"))

    init(_ files: [String: File]) { self.files = Mutex(files) }

    var requests: [String] { asked.withLock { $0 } }
    func failMissing(with error: any Error) { failure.withLock { $0 = error } }

    func cancelTasks(under folder: URL) {}
    func cancelUnclaimedLeftovers() {}

    func download(from url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await download(from: url, to: destination, wifiOnly: false, progress: progress)
    }

    @discardableResult
    func download(
        from url: URL, to destination: URL, wifiOnly: Bool, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Int? {
        guard url.lastPathComponent == "download" else { throw DownloadError.badStatus(404) }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
        asked.withLock { $0.append(id) }
        guard let file = files.withLock({ $0[id] }) else { throw failure.withLock { $0 } }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: file.bytes).write(to: destination)
        return file.length
    }
}

/// The server's answers: favourites, songs, albums and playlists; anything not here is "not found" (code 70).
private final class FakeServer: HTTPTransport, @unchecked Sendable {
    struct Content {
        var starred: [String] = []
        var starredAlbums: [String] = []
        /// Songs the server knows, by ID, with their album.
        var songs: [String: String] = [:]
        var playlists: [String: [String]] = [:]
        /// Endpoints that answer HTTP 500.
        var failing: Set<String> = []
        /// Endpoints that answer HTTP 404, as a proxy does.
        var lost: Set<String> = []
        /// What `getStarred2` leaves out, though asked for by itself it's still a favourite.
        var hidden: Set<String> = []
    }

    private let state: Mutex<Content>
    private let log = Mutex<[String]>([])

    init(_ content: Content = Content()) { state = Mutex(content) }

    func change(_ change: (inout Content) -> Void) { state.withLock { change(&$0) } }
    func count(_ endpoint: String) -> Int { log.withLock { log in log.filter { $0 == endpoint }.count } }

    func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let endpoint = url.lastPathComponent
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
        let content = state.withLock { $0 }
        log.withLock { $0.append(endpoint) }
        let star = #","starred":"2026-01-01T00:00:00Z""#
        func song(_ id: String) -> String {
            let album = content.songs[id].map { #","albumId":"\#($0)""# } ?? ""
            return #"{"id":"\#(id)","title":"Song \#(id)"\#(album)\#(content.starred.contains(id) ? star : "")}"#
        }
        func album(_ id: String, withSongs: Bool) -> String {
            let list = content.songs.filter { $0.value == id }.keys.sorted().map(song).joined(separator: ",")
            let songs = withSongs ? #","song":[\#(list)]"# : ""
            return #"{"id":"\#(id)","name":"Album \#(id)"\#(content.starredAlbums.contains(id) ? star : "")\#(songs)}"#
        }
        var payload: String?
        switch endpoint {
        case "getStarred2":
            let songs = content.starred.filter { !content.hidden.contains($0) }.map(song).joined(separator: ",")
            let albums = content.starredAlbums.filter { !content.hidden.contains($0) }
                .map { album($0, withSongs: false) }.joined(separator: ",")
            payload = #""starred2":{"song":[\#(songs)],"album":[\#(albums)]}"#
        case "getSong":
            if content.songs[id] != nil { payload = #""song":\#(song(id))"# }
        case "getAlbum":
            if content.songs.values.contains(id) { payload = #""album":\#(album(id, withSongs: true))"# }
        case "getPlaylist":
            if let songs = content.playlists[id] {
                let list = songs.map(song).joined(separator: ",")
                payload = #""playlist":{"id":"\#(id)","name":"P","entry":[\#(list)]}"#
            }
        default:
            payload = #""ok":true"#
        }
        let status = content.failing.contains(endpoint) ? 500 : content.lost.contains(endpoint) ? 404 : 200
        let body = payload.map { #"{"subsonic-response":{"status":"ok","version":"1.16.1",\#($0)}}"# }
            ?? #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"data not found"}}}"#
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
private final class ServerRig {
    let model: DownloadModel
    let server: FakeServer
    let root: URL
    let defaults: UserDefaults
    private(set) var messages: [String] = []

    /// `sharing`: another launch of the app, with the same records and settings.
    init(server: FakeServer, files: FakeFiles, sharing other: ServerRig? = nil) throws {
        self.server = server
        root = other?.root ?? FileManager.default.temporaryDirectory.appending(path: "ServerChanges-\(UUID().uuidString)")
        defaults = other?.defaults ?? UserDefaults(suiteName: "ServerChanges.\(UUID().uuidString)")!
        model = DownloadModel(transport: files, root: root, defaults: defaults, offlineCovers: OfflineCovers()) { _, _ in [] }
        model.onMessage = { [weak self] in self?.messages.append($0) }
    }

    func connect() throws {
        let client = try SubsonicClient(
            config: ServerConfig(serverURL: "http://music.invalid:4533", username: "u", password: "p"),
            coverArtSalt: "salt", transport: server
        )
        model.activate(profileID: "server", client: client)
    }

    func waitUntilIdle() async {
        await wait { self.model.running == nil && self.model.records.queue.allSatisfy(self.model.failedThisRun.contains) }
        try? await Task.sleep(for: .milliseconds(20))
    }

    func wait(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

private func song(_ id: String, size: Int? = nil, suffix: String = "mp3") -> Song {
    Song(id: id, title: "Song \(id)", album: "Album", albumID: "al", duration: 100, suffix: suffix, size: size)
}

private let details = Album(id: "al", name: "Album", songs: [])

@MainActor
@Suite struct ReplacedFileTests {
    @Test func aSongReplacedByASmallerFileDownloadsAndStays() async throws {
        let files = FakeFiles(["a": .init(bytes: 70_000, length: 70_000), "b": .init(bytes: 90_000, length: 90_000)])
        let rig = try ServerRig(server: FakeServer(), files: files)
        try rig.connect()
        // The list still has the old files' sizes: one was larger, one smaller.
        rig.model.download(album: details, songs: [song("a", size: 80_000), song("b", size: 75_000)])
        await rig.waitUntilIdle()
        #expect(rig.model.state(of: "al") == .downloaded)
        #expect(rig.messages.isEmpty && rig.model.records.queue.isEmpty)
        #expect(rig.model.records.songs["a"]?.song.size == 70_000)
        #expect(rig.model.records.songs["b"]?.song.size == 90_000)
        rig.model.saveNow()

        let again = try ServerRig(server: FakeServer(), files: files, sharing: rig)
        try again.connect()
        await again.waitUntilIdle()
        #expect(again.model.downloadedIDs == ["a", "b"])
        #expect(files.requests.sorted() == ["a", "b"])
        #expect(DownloadModel.hasDownloads(profileID: "server", root: rig.root))
    }

    @Test func aCutOffFileIsNeverKept() async throws {
        // `a` is short of its answer though larger than listed; `b` is smaller than listed with no length given;
        // `c` is whole by its answer, but far smaller than listed and than any song.
        let files = FakeFiles([
            "a": .init(bytes: 80_000, length: 90_000), "b": .init(bytes: 70_000), "c": .init(bytes: 900, length: 900),
        ])
        let rig = try ServerRig(server: FakeServer(), files: files)
        try rig.connect()
        rig.model.download(album: details, songs: [song("a", size: 70_000), song("b", size: 80_000), song("c", size: 80_000)])
        await rig.waitUntilIdle()
        #expect(rig.model.downloadedIDs.isEmpty)
        #expect(rig.model.records.queue == ["al"])
        #expect(DownloadStore.fileSizes(in: DownloadStore(profileID: "server", root: rig.root).songsDirectory).isEmpty)
    }

    /// The page's new list (another size and format under the same ID) reaches a download still waiting, and
    /// leaves what's downloaded alone.
    @Test func aRefreshTakesNewSizesAndFormats() async throws {
        let files = FakeFiles(["a": .init(bytes: 70_000, length: 70_000), "b": .init(bytes: 70_000)])
        let rig = try ServerRig(server: FakeServer(), files: files)
        try rig.connect()
        rig.model.download(album: details, songs: [song("a", size: 70_000), song("b", size: 99_000)])
        await rig.waitUntilIdle()
        #expect(rig.model.downloadedIDs == ["a"])
        rig.model.refresh(collectionID: "al", songs: [song("a", size: 200_000, suffix: "flac"), song("b", size: 70_000, suffix: "flac")])
        rig.model.saveNow()

        let again = try ServerRig(server: FakeServer(), files: files, sharing: rig)
        try again.connect()
        await again.waitUntilIdle()
        #expect(again.model.state(of: "al") == .downloaded)
        #expect(again.model.records.songs["a"]?.file == "a.mp3" && again.model.records.songs["b"]?.file == "b.flac")
        #expect(again.model.localFile(for: song("a", suffix: "flac")) != nil)
        #expect(files.requests.filter { $0 == "a" }.count == 1)
    }

    @Test func theAnswersLength() throws {
        func answer(_ status: Int, _ headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: "http://music.invalid")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        }
        #expect(DownloadError.wholeLength(of: answer(200, ["Content-Length": "900"])) == 900)
        #expect(DownloadError.wholeLength(of: answer(200, [:])) == nil)
        #expect(DownloadError.wholeLength(of: answer(200, ["Content-Length": "900", "Content-Encoding": "gzip"])) == nil)
        // Taken up again part-way: the whole's length, not the rest's.
        #expect(DownloadError.wholeLength(of: answer(206, ["Content-Length": "100", "Content-Range": "bytes 800-899/900"])) == 900)
        #expect(DownloadError.wholeLength(of: answer(206, ["Content-Length": "100", "Content-Range": "bytes 800-899/*"])) == nil)
    }
}

@MainActor
@Suite struct GoneSongTests {
    @Test func aSongGoneFromTheServerIsDroppedWithoutAWord() async throws {
        let server = FakeServer(.init(songs: ["a": "al"]))
        let files = FakeFiles(["a": .init(bytes: 70_000, length: 70_000)])
        let rig = try ServerRig(server: server, files: files)
        try rig.connect()
        rig.model.download(album: details, songs: [song("a"), song("gone")])
        await rig.waitUntilIdle()
        #expect(rig.messages.isEmpty && rig.model.records.queue.isEmpty)
        #expect(rig.model.state(of: "al") == .downloaded)
        #expect(files.requests.filter { $0 == "gone" }.count == 1)
        rig.model.saveNow()

        let again = try ServerRig(server: server, files: files, sharing: rig)
        try again.connect()
        await again.waitUntilIdle()
        #expect(again.messages.isEmpty && again.model.downloadedIDs == ["a"])
        #expect(files.requests.count == 2)
    }

    /// The music share is away (the download is refused, but the server still has the song); a proxy says 404 to
    /// everything; the network fails.
    @Test(arguments: [0, 1, 2]) func anyOtherFailureKeepsItWaiting(_ kind: Int) async throws {
        let server = FakeServer(.init(songs: kind == 0 ? ["a": "al"] : [:], lost: kind == 1 ? ["getSong"] : []))
        let files = FakeFiles([:])
        if kind == 1 { files.failMissing(with: DownloadError.badStatus(404)) }
        if kind == 2 { files.failMissing(with: URLError(.networkConnectionLost)) }
        let rig = try ServerRig(server: server, files: files)
        try rig.connect()
        rig.model.download(album: details, songs: [song("a")])
        await rig.waitUntilIdle()
        #expect(rig.model.records.queue == ["al"] && rig.messages == ["Download failed"])
        #expect(rig.model.records.collections["al"]?.songs.map(\.id) == ["a"])
    }

    @Test func finishedDownloadsStayWhenTheServerFindsNothing() async throws {
        let rig = try ServerRig(server: FakeServer(), files: FakeFiles(["a": .init(bytes: 70_000, length: 70_000)]))
        try rig.connect()
        rig.model.download(album: details, songs: [song("a")])
        await rig.waitUntilIdle()
        rig.model.saveNow()
        let again = try ServerRig(server: FakeServer(), files: FakeFiles([:]), sharing: rig)
        try again.connect()
        again.model.download(album: details, songs: [song("a"), song("b")])
        await again.waitUntilIdle()
        #expect(again.model.downloadedIDs == ["a"] && again.model.localFile(for: song("a")) != nil)
        #expect(again.model.records.collections["al"]?.songs.map(\.id) == ["a"])
    }
}

/// Smart Downloads against a server that is missing some of its music for a while.
@MainActor
@Suite struct SmartRemovalTests {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func pass(hours: Double) { now += hours * 3600 }
    }

    private let clock = Clock()
    private let server = FakeServer(.init(starred: ["a", "b", "c"], songs: ["a": "x", "b": "x", "c": "y"]))

    private func start() async throws -> (ServerRig, SmartDownloads) {
        var all: [String: FakeFiles.File] = [:]
        for id in ["a", "b", "c", "d", "e"] { all[id] = .init(bytes: 70_000, length: 70_000) }
        let rig = try ServerRig(server: server, files: FakeFiles(all))
        rig.defaults.set(["server": true], forKey: SmartDownloads.answersKey)
        let smart = SmartDownloads(downloads: rig.model, defaults: rig.defaults)
        smart.allowsNetwork = { true }
        smart.now = { [clock] in clock.now }
        rig.model.allowsAutomatic = { smart.mayDownload }
        rig.model.keepsAutomatic = { smart.isEnabled }
        rig.model.onConnect = { smart.connected() }
        rig.model.onProfileChange = { smart.serverChanged() }
        rig.model.onPlaylistChanged = { smart.playlistChanged(songs: $0, old: $1) }
        try rig.connect()
        await rig.wait { rig.model.downloadedIDs == ["a", "b", "c"] }
        await rig.waitUntilIdle()
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
        return (rig, smart)
    }

    /// One more answer read, `hours` later, and what it removes gone.
    private func look(_ rig: ServerRig, after hours: Double) async throws {
        clock.pass(hours: hours)
        let before = server.count("getStarred2")
        try rig.connect()
        await rig.wait { self.server.count("getStarred2") > before }
        try await Task.sleep(for: .milliseconds(150))
    }

    @Test func aSongUnfavouritedElsewhereGoesAfterADay() async throws {
        let (rig, _) = try await start()
        server.change { $0.starred = ["a", "b"] }
        try await look(rig, after: 1)
        try await look(rig, after: 12)
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
        try await look(rig, after: 13)
        #expect(rig.model.downloadedIDs == ["a", "b"])
        #expect(DownloadStore.fileSizes(in: DownloadStore(profileID: "server", root: rig.root).songsDirectory).count == 2)
    }

    @Test func aSongBackInBetweenStartsItsWaitAgain() async throws {
        let (rig, _) = try await start()
        server.change { $0.starred = ["a", "b"] }
        try await look(rig, after: 1)
        server.change { $0.starred = ["a", "b", "c"] }
        try await look(rig, after: 12)
        server.change { $0.starred = ["a", "b"] }
        try await look(rig, after: 13)
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
    }

    @Test func offWiFiNothingGoes() async throws {
        let (rig, smart) = try await start()
        server.change { $0.starred = ["a", "b"] }
        try await look(rig, after: 1)
        smart.allowsNetwork = { false }
        try await look(rig, after: 48)
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
        smart.allowsNetwork = { true }
        try await look(rig, after: 1)
        #expect(rig.model.downloadedIDs == ["a", "b"])
    }

    @Test func anEmptyAnswerNeverRemoves() async throws {
        let (rig, _) = try await start()
        server.change { $0.starred = [] }
        for _ in 0..<4 { try await look(rig, after: 30) }
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
        // Something is a favourite again: the list means something, and the rest goes in its time.
        server.change { $0.starred = ["a"] }
        try await look(rig, after: 1)
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
        try await look(rig, after: 25)
        #expect(rig.model.downloadedIDs == ["a"])
    }

    /// Away for days, as an unplugged disk is: the list is short, though the song is still a favourite, or the server
    /// doesn't know it at all.
    @Test func songsTheServerIsMissingStay() async throws {
        let (rig, _) = try await start()
        server.change {
            $0.hidden = ["b"]
            $0.starred = ["a", "b"]
            $0.songs["c"] = nil
        }
        for _ in 0..<4 { try await look(rig, after: 30) }
        #expect(server.count("getSong") > 0)
        #expect(rig.model.downloadedIDs == ["a", "b", "c"])
    }

    @Test func aFailedOrPartialAnswerDoesntCount() async throws {
        let (rig, _) = try await start()
        rig.model.download(playlist: Playlist(id: "p", name: "P"), songs: [song("d")])
        await rig.waitUntilIdle()
        server.change {
            $0.starred = ["a", "b"]
            $0.playlists = ["p": ["d"]]
            $0.failing = ["getPlaylist"]
        }
        try await look(rig, after: 1)
        try await look(rig, after: 48)
        #expect(rig.model.downloadedIDs == ["a", "b", "c", "d"])
        server.change { $0.failing = ["getStarred2"] }
        try await look(rig, after: 48)
        #expect(rig.model.downloadedIDs == ["a", "b", "c", "d"])
        // Whole again: its day starts now.
        server.change { $0.failing = [] }
        try await look(rig, after: 1)
        #expect(rig.model.downloadedIDs == ["a", "b", "c", "d"])
        try await look(rig, after: 25)
        #expect(rig.model.downloadedIDs == ["a", "b", "d"])
    }

    @Test func theWaitLastsAcrossLaunchesAndAFavouriteAlbumKeepsItsSongs() async throws {
        let (rig, _) = try await start()
        // `c`'s album is a favourite the list doesn't show for now.
        server.change {
            $0.starred = ["a"]
            $0.starredAlbums = ["y"]
            $0.hidden = ["y"]
        }
        try await look(rig, after: 1)
        rig.model.saveNow()
        #expect(DownloadStore(profileID: "server", root: rig.root).load().unwantedSince.keys.sorted() == ["b", "c"])
        rig.model.deactivate()
        try await look(rig, after: 25)
        #expect(rig.model.downloadedIDs == ["a", "c"])
    }

    @Test func aPlaylistsPageRemovesNothingItself() async throws {
        let (rig, _) = try await start()
        server.change { $0.playlists = ["p": ["d", "e"]] }
        rig.model.download(playlist: Playlist(id: "p", name: "P"), songs: [song("d")])
        await rig.waitUntilIdle()
        // `e` joined the playlist since: Smart Downloads fetch it.
        try await look(rig, after: 1)
        await rig.wait { rig.model.isDownloaded("e") }
        #expect(rig.model.isAutomatic("e"))
        rig.model.refresh(collectionID: "p", songs: [])
        #expect(rig.model.isDownloaded("e"))
    }

    @Test func aStarTakenOffInTheAppRemovesAtOnce() async throws {
        let (rig, smart) = try await start()
        smart.handle(.starred(song("c"), false))
        #expect(rig.model.downloadedIDs == ["a", "b"])
    }
}
