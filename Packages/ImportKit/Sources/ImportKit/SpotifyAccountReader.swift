import Foundation

/// Reads a person's Spotify library through Spotify's Web API, as a small Spotify app may in 2026 (the
/// live check of 2026-11-21): the playlists they made or collaborate on with their songs, their liked
/// songs, saved albums and followed artists. Playlists they only follow give no songs to such an app, so
/// they are named as not read. One request at a time, pages followed through `next`, Spotify's `429`
/// waited out (up to a cap), every loop capped, and a cancelled task stops at the next request.
public struct SpotifyAccountReader: Sendable {
    public struct Limits: Sendable {
        /// Pages read of one list at most (50 rows each).
        public var pagesPerList = 2000
        /// Tries of one request (a 429, a server error) before giving up.
        public var tries = 5
        /// The longest single wait asked by `Retry-After`; a longer one ends the reading.
        public var longestWait: TimeInterval = 30
        public static let standard = Limits()

        public init(pagesPerList: Int = 2000, tries: Int = 5, longestWait: TimeInterval = 30) {
            self.pagesPerList = pagesPerList
            self.tries = tries
            self.longestWait = longestWait
        }
    }

    static let api = URL(string: "https://api.spotify.com/v1")!
    static let pageRows = 50

    private let access: SpotifyAccess
    private let transport: any SpotifyTransport
    private let limits: Limits
    private let wait: @Sendable (TimeInterval) async throws -> Void

    public init(
        access: SpotifyAccess, transport: any SpotifyTransport, limits: Limits = .standard,
        wait: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.access = access
        self.transport = transport
        self.limits = limits
        self.wait = wait
    }

    /// The whole library. `progress` gets the running count of songs, albums and artists read.
    /// Throws `SpotifyFailure` or `CancellationError`.
    public func read(progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> ImportedLibrary {
        var library = ImportedLibrary(source: .spotifyAccount)
        var count = 0
        func tell(_ added: Int) {
            count += added
            progress(count)
        }

        // Who is signed in: their own playlists are told apart by it. A 403 here is the account refused.
        let me: String
        switch try await get(Self.endpoint("me")) {
        case .answer(let json):
            guard let id = json["id"] as? String, !id.isEmpty else { throw SpotifyFailure.failed }
            me = id
        case .refused(403):
            throw SpotifyFailure.accountRefused
        case .refused:
            throw SpotifyFailure.failed
        }

        // The playlists, then each one's songs (their own and collaborative ones only).
        let playlists = try await rows(of: Self.endpoint("me/playlists"))
        for case let playlist as [String: Any] in playlists {
            guard let id = playlist["id"] as? String, !id.isEmpty else { continue }
            let name = Self.text(playlist["name"]) ?? "Playlist"
            let owner = (playlist["owner"] as? [String: Any])?["id"] as? String
            guard owner == me || playlist["collaborative"] as? Bool == true else {
                library.unreadPlaylists.append(name)
                continue
            }
            let items: [Any]
            do {
                items = try await rows(of: Self.endpoint("playlists/\(id)/items"), refusalIsFailure: false)
            } catch SpotifyFailure.failed where !Task.isCancelled {
                library.playlistsFailed += 1
                continue
            }
            var songs: [ImportedSong] = []
            for row in items {
                if let song = Self.song(inRow: row) { songs.append(song) } else { library.unreadItems += 1 }
            }
            library.playlists.append(ImportedPlaylist(id: "spotify:playlist:\(id)", name: name, songs: songs))
            tell(songs.count)
        }

        // Liked songs (their rows still say `track`).
        for row in try await rows(of: Self.endpoint("me/tracks")) {
            if let song = Self.song(inRow: row) { library.savedSongs.append(song) } else { library.unreadItems += 1 }
        }
        tell(library.savedSongs.count)

        // Saved albums.
        for case let row as [String: Any] in try await rows(of: Self.endpoint("me/albums")) {
            guard let album = (row["album"] ?? row["item"]) as? [String: Any], let title = Self.text(album["name"]) else { continue }
            library.albums.append(ImportedAlbum(title: title, artist: Self.artists(album["artists"]) ?? "", sourceID: Self.text(album["uri"])))
        }
        tell(library.albums.count)

        // Followed artists (cursor paging, inside `artists`).
        for case let artist as [String: Any] in try await rows(of: Self.endpoint("me/following", type: "artist"), inside: "artists") {
            guard let name = Self.text(artist["name"]) else { continue }
            library.artists.append(ImportedArtist(name: name, sourceID: Self.text(artist["uri"])))
        }
        tell(library.artists.count)
        return library
    }

    // MARK: - Rows

    static func endpoint(_ path: String, type: String? = nil) -> URL {
        var components = URLComponents(url: api.appending(path: path), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "limit", value: "\(pageRows)")] + (type.map { [URLQueryItem(name: "type", value: $0)] } ?? [])
        return components.url!
    }

    /// Every row of a paged list. A refusal of the first page is the account refused when
    /// `refusalIsFailure` (the person's own lists), else `.failed` (one playlist); so is a list that
    /// doesn't end within the cap.
    private func rows(of first: URL, inside key: String? = nil, refusalIsFailure: Bool = true) async throws -> [Any] {
        var all: [Any] = []
        var next: URL? = first
        var seen: Set<URL> = []
        var pages = 0
        while let url = next {
            guard pages < limits.pagesPerList, seen.insert(url).inserted else { throw SpotifyFailure.failed }
            pages += 1
            switch try await get(url) {
            case .answer(let json):
                guard let page = (key.map { json[$0] } ?? json) as? [String: Any] else { throw SpotifyFailure.failed }
                all += page["items"] as? [Any] ?? []
                next = Self.nextPage(page)
            case .refused(403) where refusalIsFailure && pages == 1:
                throw SpotifyFailure.accountRefused
            case .refused:
                throw SpotifyFailure.failed
            }
        }
        return all
    }

    /// The next page's address: only Spotify's own API, so the token goes nowhere else. A cursor
    /// without `next` (`cursors.after`) is followed too.
    static func nextPage(_ page: [String: Any]) -> URL? {
        if let text = page["next"] as? String, let url = URL(string: text) {
            return url.scheme == "https" && url.host() == api.host() ? url : nil
        }
        guard let after = (page["cursors"] as? [String: Any])?["after"] as? String, !after.isEmpty,
              let href = (page["href"] as? String).flatMap(URL.init(string:)), href.host() == api.host(),
              var components = URLComponents(url: href, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "after" } + [URLQueryItem(name: "after", value: after)]
        return components.url
    }

    // MARK: - One request

    private enum Answer {
        case answer([String: Any])
        case refused(Int)
    }

    /// One GET with the access token: a 401 renews the token once, a 429 waits `Retry-After` (capped), a
    /// server error waits a little; other answers are given back.
    private func get(_ url: URL) async throws -> Answer {
        var renewed = false
        var tries = 0
        while true {
            try Task.checkCancellation()
            tries += 1
            let token = try await access.token()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await transport.send(request)
            } catch {
                try Task.checkCancellation()
                guard tries < limits.tries else { throw SpotifyFailure.failed }
                try await wait(Double(tries))
                continue
            }
            switch response.statusCode {
            case 200..<300:
                guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw SpotifyFailure.failed }
                return .answer(json)
            case 401:
                guard !renewed else { throw SpotifyFailure.failed }
                renewed = true
                _ = try await access.renew()
            case 429:
                let seconds = Self.retryAfter(response) ?? 1
                guard tries < limits.tries, seconds <= limits.longestWait else { throw SpotifyFailure.failed }
                try await wait(seconds)
            case 500...599:
                guard tries < limits.tries else { throw SpotifyFailure.failed }
                try await wait(Double(tries))
            default:
                return .refused(response.statusCode)
            }
        }
    }

    static func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        (response.value(forHTTPHeaderField: "Retry-After")).flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.map { max($0, 0) }
    }

    // MARK: - Fields

    /// A playlist's or liked songs' row: the song under `item` (playlists since 2026) or `track` (liked
    /// songs). Nil for an episode, a row with no song (removed from Spotify) or no title: counted unread.
    /// A local file (no ID, no ISRC) is kept by its title and artist.
    static func song(inRow row: Any) -> ImportedSong? {
        guard let row = row as? [String: Any],
              let song = (row["item"] as? [String: Any]) ?? (row["track"] as? [String: Any]),
              (song["type"] as? String ?? "track") == "track",
              let title = text(song["name"]) else { return nil }
        let album = song["album"] as? [String: Any]
        let milliseconds = (song["duration_ms"] as? NSNumber)?.doubleValue ?? 0
        return ImportedSong(
            title: title,
            artist: artists(song["artists"]) ?? "",
            album: text(album?["name"]),
            albumArtist: artists(album?["artists"]),
            duration: milliseconds > 0 ? milliseconds / 1000 : nil,
            isrc: text((song["external_ids"] as? [String: Any])?["isrc"]),
            sourceID: text(song["uri"])
        )
    }

    /// Artists' names joined with ", ".
    static func artists(_ value: Any?) -> String? {
        let names = (value as? [Any] ?? []).compactMap { text(($0 as? [String: Any])?["name"]) }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
