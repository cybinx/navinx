import CryptoKit
import Foundation
import Testing
@testable import ImportKit

/// A made-up Spotify: answers by path (and query), records what was asked. Shapes as the live check of
/// 2026-11-21 saw them (`docs/tools/spotify-shapes-2026-11-21.json`); every name and ID is made up.
final class SpotifyStandIn: SpotifyTransport, @unchecked Sendable {
    struct Reply {
        var status: Int
        var body: String
        var headers: [String: String] = [:]
    }

    private let lock = NSLock()
    private var replies: [String: [Reply]] = [:]
    private var asked: [URLRequest] = []

    /// Replies for a path ("/v1/me", "/api/token"), or a path with its query; several are given in turn,
    /// the last one again after that.
    func on(_ key: String, _ replies: Reply...) {
        lock.withLock { self.replies[key] = replies }
    }

    func on(_ key: String, json: String) { on(key, Reply(status: 200, body: json)) }

    var requests: [URLRequest] { lock.withLock { asked } }
    func count(_ path: String) -> Int { requests.filter { $0.url?.path() == path }.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let reply: Reply? = lock.withLock {
            asked.append(request)
            let full = url.path() + (url.query().map { "?" + $0 } ?? "")
            let key = replies[full] != nil ? full : url.path()
            guard var list = replies[key], !list.isEmpty else { return nil }
            let first = list.removeFirst()
            if !list.isEmpty { replies[key] = list }
            return first
        }
        guard let reply else { throw URLError(.cannotConnectToHost) }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        return (Data(reply.body.utf8), response)
    }
}

@Suite struct SpotifySignInTests {
    @Test func verifierAndChallengeFollowPKCE() {
        let signIn = SpotifySignIn(clientID: "0123456789abcdef0123456789abcdef")
        #expect((43...128).contains(signIn.verifier.count))
        #expect(signIn.verifier.allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })
        #expect(SpotifySignIn(clientID: "x").verifier != signIn.verifier)
        // Worked out apart (Python's hashlib and urlsafe_b64encode, padding removed).
        #expect(SpotifySignIn.challenge(for: "dBjftJeZ4CVP-mJ92K9mBVoXVvi1e-xwPZ_e8-FpMLY") == "8nSjlSTjRWSi8VDp37y2YkSzl4jtaGQ7btGLJZRQbDI")
        let expected = Data(SHA256.hash(data: Data(signIn.verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(signIn.challenge == expected)
    }

    @Test func addressCarriesTheKeyChallengeAndState() throws {
        let signIn = SpotifySignIn(clientID: "0123456789abcdef0123456789abcdef", verifier: String(repeating: "v", count: 64), state: "s1")
        let items = try #require(URLComponents(url: signIn.address, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(signIn.address.host() == "accounts.spotify.com")
        #expect(value("client_id") == "0123456789abcdef0123456789abcdef")
        #expect(value("redirect_uri") == "navinx-spotify://callback")
        #expect(value("code_challenge_method") == "S256")
        #expect(value("code_challenge") == SpotifySignIn.challenge(for: String(repeating: "v", count: 64)))
        #expect(value("state") == "s1")
        #expect(value("scope") == "playlist-read-private playlist-read-collaborative user-library-read user-follow-read")
    }

    @Test func callbackChecksTheState() {
        let signIn = SpotifySignIn(clientID: "k", state: "good")
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?code=abc&state=good")!) == .code("abc"))
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?code=abc&state=other")!) == .failed)
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?code=abc")!) == .failed)
        #expect(signIn.callback(URL(string: "elsewhere://callback?code=abc&state=good")!) == .failed)
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?error=access_denied&state=good")!) == .cancelled)
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?error=invalid_client&state=good")!) == .keyRefused)
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?error=user_not_registered&state=good")!) == .accountRefused)
        #expect(signIn.callback(URL(string: "navinx-spotify://callback?error=server_error&state=good")!) == .failed)
    }

    @Test func tokenRequestHasNoSecret() throws {
        let signIn = SpotifySignIn(clientID: "k", verifier: "ver~1", state: "s")
        let request = signIn.tokenRequest(code: "c/d")
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(request.httpMethod == "POST")
        #expect(body == "grant_type=authorization_code&code=c%2Fd&redirect_uri=navinx-spotify%3A%2F%2Fcallback&client_id=k&code_verifier=ver~1")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func tokenAnswers() throws {
        let ok = try SpotifyTokens.read(status: 200, body: Data(#"{"access_token":"a","refresh_token":"r","expires_in":3600,"token_type":"Bearer"}"#.utf8), isRefresh: false)
        #expect(ok == SpotifyTokens(accessToken: "a", refreshToken: "r", lifetime: 3600))
        #expect(throws: SpotifyFailure.keyRefused) {
            try SpotifyTokens.read(status: 400, body: Data(#"{"error":"invalid_client","error_description":"Invalid client"}"#.utf8), isRefresh: true)
        }
        #expect(throws: SpotifyFailure.signInLapsed) {
            try SpotifyTokens.read(status: 400, body: Data(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#.utf8), isRefresh: true)
        }
        #expect(throws: SpotifyFailure.failed) {
            try SpotifyTokens.read(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8), isRefresh: false)
        }
        #expect(throws: SpotifyFailure.failed) { try SpotifyTokens.read(status: 503, body: Data(), isRefresh: true) }
    }
}

@Suite struct SpotifyAccountReaderTests {
    static let me = #"{"id":"me1","display_name":"Someone","images":[],"followers":{"href":null,"total":0}}"#

    static func song(_ name: String, artist: String = "The Quiet Fields", album: String = "Harbour", isrc: String? = "XX0000000001", local: Bool = false, type: String = "track") -> String {
        let ids = isrc.map { #"{"isrc":"\#($0)"}"# } ?? "{}"
        let uri = local ? "spotify:local:a:b:\(name):100" : "spotify:\(type):\(name.lowercased())"
        return #"{"album":{"name":"\#(album)","artists":[{"name":"\#(artist)"}]},"artists":[{"name":"\#(artist)"},{"name":"Guest"}],"duration_ms":201000,"external_ids":\#(ids),"id":null,"is_local":\#(local),"name":"\#(name)","type":"\#(type)","uri":"\#(uri)"}"#
    }

    static func page(_ rows: [String], next: String? = nil) -> String {
        #"{"href":"https://api.spotify.com/v1/x","items":[\#(rows.joined(separator: ","))],"limit":50,"next":\#(next.map { "\"\($0)\"" } ?? "null"),"offset":0,"previous":null,"total":\#(rows.count)}"#
    }

    static func playlist(_ id: String, _ name: String, owner: String, collaborative: Bool = false) -> String {
        #"{"collaborative":\#(collaborative),"id":"\#(id)","items":{"href":"h","total":1},"name":"\#(name)","owner":{"id":"\#(owner)","type":"user"},"public":false,"type":"playlist"}"#
    }

    static func access(_ spotify: SpotifyStandIn, kept: Box = Box()) -> SpotifyAccess {
        SpotifyAccess(clientID: "0123456789abcdef0123456789abcdef", refreshToken: "r0", transport: spotify) { kept.set($0) }
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String?] = []
        func set(_ value: String?) { lock.withLock { values.append(value) } }
        var all: [String?] { lock.withLock { values } }
    }

    /// The token endpoint and an empty library around what a test sets.
    static func standIn() -> SpotifyStandIn {
        let spotify = SpotifyStandIn()
        spotify.on("/api/token", json: #"{"access_token":"a1","token_type":"Bearer","expires_in":3600,"scope":"x"}"#)
        spotify.on("/v1/me", json: me)
        spotify.on("/v1/me/playlists", json: page([]))
        spotify.on("/v1/me/tracks", json: page([]))
        spotify.on("/v1/me/albums", json: page([]))
        spotify.on("/v1/me/following", json: #"{"artists":{"cursors":{"after":null},"href":"https://api.spotify.com/v1/me/following?type=artist&limit=50","items":[],"limit":50,"next":null,"total":0}}"#)
        return spotify
    }

    static func reader(_ spotify: SpotifyStandIn, limits: SpotifyAccountReader.Limits = .standard, waits: Box = Box()) -> SpotifyAccountReader {
        SpotifyAccountReader(access: access(spotify), transport: spotify, limits: limits) { seconds in waits.set("\(seconds)") }
    }

    @Test func readsTheWholeLibrary() async throws {
        let spotify = Self.standIn()
        spotify.on("/v1/me/playlists", json: Self.page([
            Self.playlist("p1", "Road Trip", owner: "me1"),
            Self.playlist("p2", "Friends' Mix", owner: "friend", collaborative: true),
            Self.playlist("p3", "Their Hits", owner: "someone-else"),
        ]))
        // Playlists' rows under `item`; one is a local file, one an episode, one gone from Spotify.
        spotify.on("/v1/playlists/p1/items", json: Self.page([
            #"{"added_at":"t","is_local":false,"item":\#(Self.song("Paper Lanterns"))}"#,
            #"{"added_at":"t","is_local":true,"item":\#(Self.song("Home Tape", isrc: nil, local: true))}"#,
            #"{"added_at":"t","is_local":false,"item":\#(Self.song("Episode 4", type: "episode"))}"#,
            #"{"added_at":"t","is_local":false,"item":null}"#,
        ]))
        spotify.on("/v1/playlists/p2/items", json: Self.page([#"{"added_at":"t","item":\#(Self.song("Kettle Song"))}"#]))
        // Liked songs' rows still under `track`.
        spotify.on("/v1/me/tracks", json: Self.page([#"{"added_at":"t","track":\#(Self.song("Low Tide"))}"#]))
        spotify.on("/v1/me/albums", json: Self.page([#"{"added_at":"t","album":{"name":"Harbour","artists":[{"name":"The Quiet Fields"}],"id":"al1","uri":"spotify:album:al1"}}"#]))
        spotify.on("/v1/me/following", json: #"{"artists":{"cursors":{"after":null},"href":"h","items":[{"name":"Moss & Ember","id":"ar1","uri":"spotify:artist:ar1"}],"limit":50,"next":null,"total":1}}"#)

        let counts = Box()
        let library = try await Self.reader(spotify).read { counts.set("\($0)") }
        #expect(library.source == .spotifyAccount)
        #expect(library.playlists.map(\.name) == ["Road Trip", "Friends' Mix"])
        #expect(library.playlists[0].id == "spotify:playlist:p1")
        #expect(library.playlists[0].songs == [
            ImportedSong(title: "Paper Lanterns", artist: "The Quiet Fields, Guest", album: "Harbour", albumArtist: "The Quiet Fields",
                         duration: 201, isrc: "XX0000000001", sourceID: "spotify:track:paper lanterns"),
            ImportedSong(title: "Home Tape", artist: "The Quiet Fields, Guest", album: "Harbour", albumArtist: "The Quiet Fields",
                         duration: 201, isrc: nil, sourceID: "spotify:local:a:b:Home Tape:100"),
        ])
        #expect(library.unreadItems == 2)
        #expect(library.unreadPlaylists == ["Their Hits"])
        #expect(library.playlistsFailed == 0)
        #expect(library.savedSongs.map(\.title) == ["Low Tide"])
        #expect(library.albums == [ImportedAlbum(title: "Harbour", artist: "The Quiet Fields", sourceID: "spotify:album:al1")])
        #expect(library.artists == [ImportedArtist(name: "Moss & Ember", sourceID: "spotify:artist:ar1")])
        #expect(counts.all.last == "6")
        // A followed playlist's songs are never asked for.
        #expect(spotify.count("/v1/playlists/p3/items") == 0)
        // Every call carries the access token, one at a time.
        #expect(spotify.requests.filter { $0.url?.host() == "api.spotify.com" }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer a1" })
    }

    @Test func followsPagesAndCursors() async throws {
        let spotify = Self.standIn()
        spotify.on("/v1/me/tracks", json: Self.page([#"{"track":\#(Self.song("One"))}"#], next: "https://api.spotify.com/v1/me/tracks?offset=50&limit=50"))
        spotify.on("/v1/me/tracks?offset=50&limit=50", json: Self.page([#"{"track":\#(Self.song("Two"))}"#]))
        spotify.on("/v1/me/following", json: #"{"artists":{"cursors":{"after":"ar1"},"href":"https://api.spotify.com/v1/me/following?type=artist&limit=50","items":[{"name":"A","uri":"spotify:artist:ar1"}],"limit":50,"next":"https://api.spotify.com/v1/me/following?type=artist&after=ar1&limit=50","total":2}}"#)
        spotify.on("/v1/me/following?type=artist&after=ar1&limit=50", json: #"{"artists":{"cursors":{"after":null},"href":"h","items":[{"name":"B","uri":"spotify:artist:ar2"}],"limit":50,"next":null,"total":2}}"#)
        let library = try await Self.reader(spotify).read()
        #expect(library.savedSongs.map(\.title) == ["One", "Two"])
        #expect(library.artists.map(\.name) == ["A", "B"])
    }

    @Test func aNextPageOffSpotifyIsNotFollowed() {
        #expect(SpotifyAccountReader.nextPage(["next": "https://elsewhere.example/v1/me/tracks?offset=50"]) == nil)
        #expect(SpotifyAccountReader.nextPage(["next": "http://api.spotify.com/v1/me/tracks?offset=50"]) == nil)
        #expect(SpotifyAccountReader.nextPage(["next": NSNull()]) == nil)
    }

    @Test func aLoopingListStopsAtItsCap() async throws {
        let spotify = Self.standIn()
        // The same page again and again.
        spotify.on("/v1/me/tracks", json: Self.page([#"{"track":\#(Self.song("One"))}"#], next: "https://api.spotify.com/v1/me/tracks?limit=50"))
        await #expect(throws: SpotifyFailure.failed) { try await Self.reader(spotify).read() }
        #expect(spotify.count("/v1/me/tracks") <= 2)

        let endless = Self.standIn()
        for page in 0..<5 {
            endless.on("/v1/me/tracks\(page == 0 ? "" : "?offset=\(page)")", json: Self.page([], next: "https://api.spotify.com/v1/me/tracks?offset=\(page + 1)"))
        }
        await #expect(throws: SpotifyFailure.failed) { try await Self.reader(endless, limits: .init(pagesPerList: 3)).read() }
        #expect(endless.count("/v1/me/tracks") == 3)
    }

    @Test func waitsOutARateLimitWithinItsCap() async throws {
        let spotify = Self.standIn()
        spotify.on("/v1/me/tracks",
                   SpotifyStandIn.Reply(status: 429, body: "", headers: ["Retry-After": "2"]),
                   SpotifyStandIn.Reply(status: 200, body: Self.page([#"{"track":\#(Self.song("One"))}"#])))
        let waits = Box()
        let library = try await Self.reader(spotify, waits: waits).read()
        #expect(library.savedSongs.count == 1)
        #expect(waits.all == ["2.0"])

        let tooLong = Self.standIn()
        tooLong.on("/v1/me/tracks", SpotifyStandIn.Reply(status: 429, body: "", headers: ["Retry-After": "3600"]))
        await #expect(throws: SpotifyFailure.failed) { try await Self.reader(tooLong).read() }

        let always = Self.standIn()
        always.on("/v1/me/tracks", SpotifyStandIn.Reply(status: 429, body: "", headers: ["Retry-After": "1"]))
        await #expect(throws: SpotifyFailure.failed) { try await Self.reader(always, limits: .init(tries: 3)).read() }
        #expect(always.count("/v1/me/tracks") == 3)
    }

    @Test func refusals() async throws {
        // The account isn't on the key's list: Spotify's 403 on the first call.
        let refused = Self.standIn()
        refused.on("/v1/me", SpotifyStandIn.Reply(status: 403, body: #"{"error":{"status":403,"message":"Forbidden"}}"#))
        await #expect(throws: SpotifyFailure.accountRefused) { try await Self.reader(refused).read() }

        // An own playlist refused: the rest is read, the playlist counted.
        let partial = Self.standIn()
        partial.on("/v1/me/playlists", json: Self.page([Self.playlist("p1", "Mine", owner: "me1"), Self.playlist("p2", "Also Mine", owner: "me1")]))
        partial.on("/v1/playlists/p1/items", SpotifyStandIn.Reply(status: 403, body: #"{"error":{"status":403,"message":"Forbidden"}}"#))
        partial.on("/v1/playlists/p2/items", json: Self.page([#"{"item":\#(Self.song("One"))}"#]))
        let library = try await Self.reader(partial).read()
        #expect(library.playlists.map(\.name) == ["Also Mine"])
        #expect(library.playlistsFailed == 1)
        #expect(library.unreadPlaylists.isEmpty)

        // The key refused at the refresh: the kept sign-in goes.
        let key = Self.standIn()
        key.on("/api/token", SpotifyStandIn.Reply(status: 400, body: #"{"error":"invalid_client","error_description":"Invalid client"}"#))
        let kept = Box()
        let reader = SpotifyAccountReader(access: Self.access(key, kept: kept), transport: key)
        await #expect(throws: SpotifyFailure.keyRefused) { try await reader.read() }
        #expect(kept.all == [nil])

        // The refresh token revoked: sign in again.
        let lapsed = Self.standIn()
        lapsed.on("/api/token", SpotifyStandIn.Reply(status: 400, body: #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#))
        await #expect(throws: SpotifyFailure.signInLapsed) { try await Self.reader(lapsed).read() }
    }

    @Test func a401RenewsTheTokenOnceAndKeepsARotatedRefreshToken() async throws {
        let spotify = Self.standIn()
        spotify.on("/api/token",
                   SpotifyStandIn.Reply(status: 200, body: #"{"access_token":"a1","expires_in":3600}"#),
                   SpotifyStandIn.Reply(status: 200, body: #"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#))
        spotify.on("/v1/me", SpotifyStandIn.Reply(status: 401, body: ""), SpotifyStandIn.Reply(status: 200, body: Self.me))
        let kept = Box()
        let library = try await SpotifyAccountReader(access: Self.access(spotify, kept: kept), transport: spotify).read()
        #expect(library.isEmpty)
        #expect(kept.all == ["r2"])
        #expect(spotify.count("/api/token") == 2)
    }

    @Test func cancelStopsTheReading() async throws {
        let spotify = Self.standIn()
        spotify.on("/v1/me/tracks", SpotifyStandIn.Reply(status: 429, body: "", headers: ["Retry-After": "5"]))
        let reader = SpotifyAccountReader(access: Self.access(spotify), transport: spotify) { seconds in
            try await Task.sleep(for: .seconds(seconds))
        }
        let task = Task { try await reader.read() }
        while spotify.count("/v1/me/tracks") == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(spotify.count("/v1/me/albums") == 0)
    }

    @Test func aLibraryKeepsItsUnreadPlaylists() throws {
        var library = ImportedLibrary(source: .spotifyAccount, unreadPlaylists: ["Their Hits"], playlistsFailed: 1)
        let decoded = try JSONDecoder().decode(ImportedLibrary.self, from: JSONEncoder().encode(library))
        #expect(decoded == library)
        library.merge(ImportedLibrary(source: .spotifyAccount, unreadPlaylists: ["Other"], playlistsFailed: 2))
        #expect(library.unreadPlaylists == ["Their Hits", "Other"])
        #expect(library.playlistsFailed == 3)
    }
}
