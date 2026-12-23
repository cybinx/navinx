import AppCore
import Foundation
import Observation
import PlaybackKit
import SharedKit
import SubsonicKit
import UIKit

/// The car's content (C71 part B): the app's real library, online and offline, for the car's screens.
///
/// The car can run with no window, so this reads only what outlives one: the saved library
/// (`LibraryCache`, through `SavedLibrary`'s owner), `RecommendationModel`, `DownloadModel`, the
/// favourite playlists' keys and, for a page's own fetch, the account's client. **It never starts a
/// library sync**: the window's would race it over the saved copy. With no saved copy yet (a phone
/// that has only ever been opened in the car), the Library's lists come from the server, capped.
/// Every page and every tap first brings the app to "ready to play" as Siri's requests do (C39).
@MainActor
final class CarContentModel: CarContent {
    private let services: IntentServices
    private let recommendations: RecommendationModel
    private let defaults: UserDefaults

    private var account: AccountModel { services.account }
    private var player: PlayerModel { services.player }
    private var downloads: DownloadModel { services.downloads }

    /// The last answer of `ensureReady`: before the phone's first unlock the account can't say so itself.
    private var lastReadiness: Readiness?
    /// The songs each page was last built from, for "from this song on".
    private var lists: [CarDestination: CarContentSongs] = [:]
    /// The saved library as last read, with the cache's version then (read again when it changes).
    private var saved: (owner: SavedLibrary.Owner, version: Int, snapshot: LibrarySnapshot)?
    /// With no saved copy: the server's lists, kept a few minutes.
    private var fetched: (account: String, at: Date, library: CarContentLibrary)?
    /// Home's recommended rows, ranked again when `HomeFeed.key` changes (as Home's).
    private var feed: (key: String, feed: HomeFeed)?
    /// The favourite playlists' songs for Home (its keys are read again when they change).
    private var pinned = PinnedPlaylistsModel()
    /// New's sections as last fetched (a mix is the same mix until it's an hour old, as the New tab
    /// keeps its sections until a refresh).
    private var newSections: [String: (at: Date, albums: [Album]?, songs: [Song]?)] = [:]
    /// Whose library the caches above hold (`AccountKey.mark`).
    private var cachedAccount: String?

    private var listeners: [UUID: AsyncStream<CarChange>.Continuation] = [:]
    private var isWatching = false
    private var sentState: CarState?
    private var libraryMark: LibraryMark?
    private var pendingLibrary: Task<Void, Never>?

    private static let fetchedAge: TimeInterval = 10 * 60
    /// After a fetch where a list failed: soon asked again, so its page can recover (N109).
    private static let failedFetchAge: TimeInterval = 20
    private static let newSectionAge: TimeInterval = 60 * 60

    /// `services` is the app's (`IntentServices.shared`, registered in `NavinxApp.init`).
    init(services: IntentServices, recommendations: RecommendationModel, defaults: UserDefaults = .standard) {
        self.services = services
        self.recommendations = recommendations
        self.defaults = defaults
    }

    // MARK: State

    var state: CarState {
        Self.state(
            account.state, hasClient: account.client != nil, isApproving: account.approval != nil,
            canGoOffline: account.hasAnythingOffline, wasLocked: lastReadiness == .locked
        )
    }

    /// The car's state from the account's.
    static func state(
        _ account: AccountModel.State, hasClient: Bool, isApproving: Bool, canGoOffline: Bool, wasLocked: Bool
    ) -> CarState {
        // A device waiting for its approval: only the phone can go on.
        if isApproving { return .signedOut }
        switch account {
        case .unknown: return wasLocked ? .locked : .connecting
        case .authenticating: return .connecting
        case .authenticated: return hasClient ? .ready(isOnline: true) : .connecting
        case .offlineMode: return .ready(isOnline: false)
        // With downloads, the content goes to them by itself (`prepare`).
        case .serverUnreachable: return canGoOffline ? .connecting : .unreachable
        case .unauthenticated, .error: return .signedOut
        }
    }

    func tabs() -> [CarTab] { CarContentPages.tabs }

    private enum Mode {
        case online(SubsonicClient)
        case offline

        var isOffline: Bool { if case .offline = self { true } else { false } }
        var client: SubsonicClient? { if case .online(let client) = self { client } else { nil } }
    }

    /// Ready to play, as Siri's requests are (`IntentServices.play`): signed in with no window if need be;
    /// out of reach with downloads, offline mode, which goes back online by itself (D146). A page goes
    /// offline to show what's downloaded (plan choice 5); a tap only with something there to play
    /// (`playsOffline`, the check's D3 as Siri's requests have it).
    private func prepare(playsOffline: (() -> Bool)? = nil) async throws(IntentAnswer) -> Mode {
        let readiness = await services.readiness.ensureReady()
        lastReadiness = readiness
        defer { connectionChanged() }
        switch readiness {
        case .online:
            guard let client = account.client else { throw .unreachable }
            return .online(client)
        case .offline:
            return .offline
        case .locked:
            throw .locked
        case .signedOut:
            throw .signIn
        case .unreachable(let canGoOffline):
            guard canGoOffline else { throw .unreachable }
            if let playsOffline {
                services.loadDownloads()
                guard playsOffline() else { throw .unreachable }
            }
            guard services.readiness.goOffline() == .offline else { throw .unreachable }
            return .offline
        }
    }

    // MARK: Pages

    func page(_ destination: CarDestination, limits: CarLimits) async -> CarPage {
        let mode: Mode
        do {
            mode = try await prepare()
        } catch {
            return CarPage(title: Self.title(of: destination), sections: [], emptyText: error.message, isFailure: true)
        }
        let built = await build(destination, mode: mode, limits: limits)
        if let songs = built.songs { lists[destination] = songs }
        return built.page
    }

    private static func title(of destination: CarDestination) -> String {
        switch destination {
        case .home: "Home"
        case .new: "New"
        case .playlists: "Playlists"
        case .library: "Library"
        case .newSection(let title): title
        case .albums: "Albums"
        case .artists: "Artists"
        case .favorites: "Liked Songs"
        case .downloads: "Downloaded Songs"
        case .album, .artist, .playlist: ""
        case .queue: "Up Next"
        }
    }

    var currentSongID: String? { player.currentSong?.id }

    private func build(_ destination: CarDestination, mode: Mode, limits: CarLimits) async -> CarContentBuilt {
        forgetIfAccountChanged()
        let isOffline = mode.isOffline
        switch destination {
        case .home:
            let input = await homeInput(mode)
            return CarContentPages.home(
                input, isOffline: isOffline, downloads: downloadsNow, limits: limits, currentSongID: currentSongID
            )

        case .new:
            return CarContentBuilt(page: CarContentPages.new(isOnline: !isOffline, limits: limits))

        case .newSection(let title):
            guard let client = mode.client else {
                return CarContentBuilt(page: CarPage(title: title, sections: [], emptyText: CarContentPages.newNeedsServer))
            }
            let section = await newSection(title, client: client)
            return CarContentPages.newSection(
                title, albums: section.albums, songs: section.songs, limits: limits, currentSongID: currentSongID
            )

        case .playlists:
            let playlists = isOffline ? CarContentPages.offlinePlaylists(downloadsNow) : await library(mode).playlists
            return CarContentBuilt(page: CarContentPages.playlists(playlists, order: playlistOrder, limits: limits))

        case .library:
            let playlists = isOffline ? CarContentPages.offlinePlaylists(downloadsNow) : await library(mode).playlists
            return CarContentBuilt(page: CarContentPages.library(
                playlists: playlists, downloadedCount: downloads.downloadedIDs.count, order: playlistOrder, limits: limits
            ))

        case .albums(let letter):
            let albums = isOffline ? downloads.downloadedAlbums : await library(mode).albums
            return CarContentBuilt(page: CarContentPages.albums(albums, letter: letter, limits: limits))

        case .artists(let letter):
            let artists = isOffline ? downloadsNow.artists : await library(mode).artists
            return CarContentBuilt(page: CarContentPages.artists(artists, letter: letter, limits: limits))

        case .favorites:
            guard let client = mode.client else {
                // As the phone's Favorites offline: the list is the server's.
                return CarContentBuilt(page: CarPage(title: "Liked Songs", sections: [], emptyText: "Favorites need your server"))
            }
            guard let starred = try? await client.starred() else {
                return CarContentBuilt(page: CarPage(title: "Liked Songs", sections: [], emptyText: "Error loading favorites", isFailure: true))
            }
            // A song un-favourited this run leaves the list, as on the phone.
            let songs = starred.songs.filter { player.latest($0).starred }
            return CarContentPages.songs(
                title: "Liked Songs", songs: songs, list: .favorites, playTitle: "Play All",
                request: { .favorites(shuffle: $0) }, emptyText: "No favorite songs yet", limits: limits,
                currentSongID: currentSongID
            )

        case .downloads:
            return CarContentPages.songs(
                title: "Downloaded Songs", songs: downloads.offlineSongs, list: .downloads, request: nil,
                emptyText: "No downloaded songs yet", limits: limits, currentSongID: currentSongID
            )

        case .album(let id):
            return await albumPage(id, mode: mode, limits: limits)

        case .playlist(let id):
            return await playlistPage(id, mode: mode, limits: limits)

        case .artist(let id):
            return CarContentBuilt(page: await artistPage(id, mode: mode, limits: limits))

        case .queue:
            return CarContentBuilt(page: CarContentPages.queue(player.queue, currentIndex: player.currentIndex, limits: limits))
        }
    }

    private func albumPage(_ id: String, mode: Mode, limits: CarLimits) async -> CarContentBuilt {
        let title: String
        let songs: [Song]
        if let client = mode.client {
            do {
                let album = try await client.album(id: id)
                title = album.name
                songs = album.songs
            } catch {
                let isGone = DetailLogic.isMissing(error)
                let text = isGone ? "Album not found" : "Error loading album"
                return CarContentBuilt(page: CarPage(title: "", sections: [], emptyText: text, isFailure: !isGone))
            }
        } else {
            // Offline, the downloaded songs alone.
            title = downloads.album(id: id)?.name ?? ""
            songs = OfflineLogic.sortedTracks(downloads.songsByAlbum[id] ?? [])
        }
        return CarContentPages.songs(
            title: title, songs: songs, list: .album(id: id), request: { .album(id: id, shuffle: $0) },
            emptyText: mode.isOffline ? IntentAnswer.notDownloaded.message : "Album not found", limits: limits,
            currentSongID: currentSongID
        )
    }

    private func playlistPage(_ id: String, mode: Mode, limits: CarLimits) async -> CarContentBuilt {
        let title: String
        let songs: [Song]
        if let client = mode.client {
            do {
                let playlist = try await client.playlist(id: id)
                title = playlist.name
                songs = playlist.songs ?? []
            } catch {
                let isGone = DetailLogic.isMissing(error)
                let text = isGone ? "Playlist not found" : "Error loading playlist"
                return CarContentBuilt(page: CarPage(title: "", sections: [], emptyText: text, isFailure: !isGone))
            }
        } else {
            let saved = downloads.playlist(id: id)
            title = saved?.name ?? ""
            songs = (saved?.songs ?? []).filter { downloads.isDownloaded($0.id) }
        }
        return CarContentPages.songs(
            title: title, songs: songs, list: .playlist(id: id), request: { .playlist(id: id, shuffle: $0) },
            emptyText: mode.isOffline ? IntentAnswer.notDownloaded.message : "No songs in this playlist", limits: limits,
            currentSongID: currentSongID
        )
    }

    private func artistPage(_ id: String, mode: Mode, limits: CarLimits) async -> CarPage {
        guard let client = mode.client else {
            let downloaded = downloadsNow
            let albums = OfflineLogic.artistAlbums(artistID: id, libraryAlbums: downloaded.albums)
            let name = downloaded.artists.first { $0.id == id }?.name ?? albums.first?.artist ?? ""
            let canPlay = downloaded.songs.contains { $0.artistID == id }
            return CarContentPages.artist(id: id, name: name, albums: albums, canPlay: canPlay, limits: limits)
        }
        let artist: Artist
        do {
            artist = try await client.artist(id: id)
        } catch {
            return CarPage(title: "", sections: [], emptyText: "Artist not found", isFailure: !DetailLogic.isMissing(error))
        }
        return CarContentPages.artist(id: id, name: artist.name, albums: artist.albums, canPlay: true, limits: limits)
    }

    // MARK: What the pages read

    private var downloadsNow: CarContentDownloads {
        CarContentDownloads(
            songIDs: downloads.downloadedIDs, songs: downloads.offlineSongs, albums: downloads.downloadedAlbums,
            songsByAlbum: downloads.songsByAlbum, playlists: downloads.downloadedPlaylists
        )
    }

    /// Another account (or none): what was kept for the last one goes.
    private func forgetIfAccountChanged() {
        let now = account.active?.accountKey.mark
        guard now != cachedAccount else { return }
        cachedAccount = now
        lists = [:]
        saved = nil
        fetched = nil
        feed = nil
        newSections = [:]
        pinned = PinnedPlaylistsModel(defaults: defaults)
    }

    /// The saved library of the account signed in, read again only when the cache has changed since.
    private func savedSnapshot() async -> LibrarySnapshot? {
        guard let owner = SavedLibrary.shared.owner() else { return nil }
        // Taken before the read: a save during it makes the next look read again.
        let version = LibraryCache.standard.version
        if let saved, saved.owner == owner, saved.version == version { return saved.snapshot }
        guard let snapshot = await LibraryCache.standard.load(key: owner.profileID, account: owner.account) else {
            saved = nil
            return nil
        }
        saved = (owner, version, snapshot)
        return snapshot
    }

    /// The saved library; with none, online, the server's lists (one page of albums: capped).
    private func library(_ mode: Mode) async -> CarContentLibrary {
        if let snapshot = await savedSnapshot() { return CarContentLibrary(snapshot) }
        guard let client = mode.client else { return CarContentLibrary() }
        let mark = account.active?.accountKey.mark ?? ""
        if let fetched, fetched.account == mark, -fetched.at.timeIntervalSinceNow < Self.fetchedAge {
            return fetched.library
        }
        async let albums = try? client.albumList(.alphabeticalByName, size: 500)
        async let latest = try? client.albumList(.recent, size: 20)
        async let artists = try? client.artists()
        async let playlists = try? client.playlists()
        async let random = try? client.randomSongs(size: 50)
        // A list that fails keeps the one fetched before (N109), so its page doesn't empty.
        let kept = fetched?.account == mark ? fetched?.library : nil
        let found = await (albums: albums, latest: latest, artists: artists, playlists: playlists, random: random)
        let library = CarContentLibrary(
            albums: found.albums ?? kept?.albums ?? [], latestAlbums: found.latest ?? kept?.latestAlbums ?? [],
            artists: found.artists ?? kept?.artists ?? [], playlists: found.playlists ?? kept?.playlists ?? [],
            randomSongs: found.random ?? kept?.randomSongs ?? []
        )
        let isWhole = found.albums != nil && found.latest != nil && found.artists != nil && found.playlists != nil && found.random != nil
        fetched = (mark, isWhole ? .now : Date(timeIntervalSinceNow: Self.failedFetchAge - Self.fetchedAge), library)
        return library
    }

    private func homeInput(_ mode: Mode) async -> CarHomeInput {
        let library = await library(mode)
        var input = CarHomeInput(library: library, feed: await homeFeed(library.feedSongs, isLibraryWhole: !library.songs.isEmpty))
        input.showsPinned = defaults.bool(forKey: PinnedPlaylistsModel.showOnHomeKey)
        guard input.showsPinned else { return input }
        let current = PinnedPlaylistsModel(defaults: defaults)
        if current.ids != pinned.ids { pinned = current }
        input.pinnedIDs = pinned.ids
        if let client = mode.client {
            await pinned.loadSongs(library.playlists, client: client)
            input.pinned = pinned.homeRows(library.playlists)
        }
        return input
    }

    /// Ranked off the main thread, and kept until the key changes, as Home's: with today's seed and no
    /// pulls to refresh, so the car shows the rows Home showed before any pull (N78, D302).
    private func homeFeed(_ songs: [Song], isLibraryWhole: Bool) async -> HomeFeed {
        let data = recommendations.data
        let seed = FeedSeed(day: .now, account: account.active?.accountKey.mark ?? "")
        let key = HomeFeed.key(data: data, songCount: songs.count, isLibraryWhole: isLibraryWhole, seed: seed)
        if let feed, feed.key == key { return feed.feed }
        let hour = Calendar.current.component(.hour, from: .now)
        let ranked = await Task.detached(priority: .userInitiated) {
            HomeFeed.make(data: data, songs: songs, hour: hour, seed: seed)
        }.value
        feed = (key, ranked)
        return ranked
    }

    private func newSection(_ title: String, client: SubsonicClient) async -> (albums: [Album]?, songs: [Song]?) {
        if let kept = newSections[title], -kept.at.timeIntervalSinceNow < Self.newSectionAge { return (kept.albums, kept.songs) }
        var albums: [Album]?
        var songs: [Song]?
        switch title {
        case "Featured": albums = try? await NewFeed.hero(client)
        case "Fresh From Artists You Play": albums = (try? await NewFeed.artistNewArrivals(client))?.albums
        case "Rediscover": albums = try? await NewFeed.rediscover(client)
        case "Recently Added": albums = try? await NewFeed.latestAdditions(client)
        case "Mix For You": songs = try? await NewFeed.mix(client)
        default: return ([], nil)
        }
        // A failure isn't kept: the next look tries again.
        if albums != nil || songs != nil { newSections[title] = (.now, albums, songs) }
        return (albums, songs)
    }

    // MARK: Playing

    func perform(_ command: CarPlayCommand) async throws(IntentAnswer) {
        switch command {
        case .request(let request):
            // Siri's own path (C39), offline included.
            try await services.play(request)
        case .songs(let destination, let index):
            // Out of reach, offline mode only if the list it plays has a downloaded song (the check's D3).
            let kept = lists[destination]
            let mode = try await prepare(playsOffline: { [downloads] in
                CarContentPages.playsOffline(kept, startAt: index, isDownloaded: downloads.isDownloaded)
            })
            guard let list = await songs(for: destination, mode: mode)?.locate(index) else { throw .nothingToPlay }
            guard let playable = CarContentPages.playable(list, isOffline: mode.isOffline, isDownloaded: downloads.isDownloaded)
            else { throw mode.isOffline ? .notDownloaded : .nothingToPlay }
            // As a song row on the phone: this list, from this song.
            player.playSong(playable.songs[playable.index], playlist: playable.songs, startIndex: playable.index)
            // A song of a playlist's page: a play of the playlist, as on the phone (D385).
            if case .playlist(let id) = destination { PlaylistPlays.record(id, profile: account.active) }
        case .queue(let index):
            guard player.queue.indices.contains(index) else { throw .nothingToPlay }
            player.skip(toIndex: index)
        case .toggleFavorite:
            guard player.currentSong != nil else { throw .nothingToPlay }
            // The heart is the server's: offline, as Siri says it.
            guard account.client != nil else { throw .needsServer }
            await player.toggleFavorite()
            send(.song)
        case .toggleShuffle:
            // The phone's own buttons' calls (`NowPlayingView`); the system's buttons show the new mode.
            player.toggleShuffle()
        case .cycleRepeat:
            player.toggleRepeat()
        }
    }

    /// The songs a page was last built from, else built again; for the lists that only open (a row that
    /// plays instead), the songs of what they list.
    private func songs(for destination: CarDestination, mode: Mode) async -> CarContentSongs? {
        if let kept = lists[destination] { return kept }
        switch destination {
        case .albums(let letter):
            let albums = mode.isOffline ? downloads.downloadedAlbums : await library(mode).albums
            let shown = letter.map { letter in albums.filter { CarContentPages.letter(of: $0.name) == letter } } ?? albums
            let sorted = CarContentPages.byName(shown, name: \.name)
            let from = mode.isOffline ? downloads.offlineSongs : await library(mode).songs
            let songs = CarContentPages.songs(ofAlbums: sorted, from: from)
            if !songs.isEmpty || mode.isOffline { return CarContentSongs(songs) }
            guard let client = mode.client else { return nil }
            return CarContentSongs(await Self.songs(of: sorted, client: client))
        case .artists(let letter):
            let artists = mode.isOffline ? downloadsNow.artists : await library(mode).artists
            let shown = letter.map { letter in artists.filter { CarContentPages.letter(of: $0.name) == letter } } ?? artists
            let from = mode.isOffline ? downloads.offlineSongs : await library(mode).songs
            let songs = CarContentPages.songs(ofArtists: Set(shown.map(\.id)), from: from)
            if !songs.isEmpty || mode.isOffline { return CarContentSongs(songs) }
            guard let client = mode.client else { return nil }
            var top: [Song] = []
            for artist in CarContentPages.byName(shown, name: \.name).prefix(3) {
                top += (try? await client.topSongs(artistID: artist.id)) ?? []
            }
            return CarContentSongs(top)
        case .newSection(let title) where !(CarContentPages.newSections.first { $0.title == title }?.isSongs ?? true):
            guard let client = mode.client, let albums = await newSection(title, client: client).albums else { return nil }
            return CarContentSongs(await Self.songs(of: albums, client: client))
        default:
            let built = await build(destination, mode: mode, limits: CarContentPages.unlimited)
            if let songs = built.songs { lists[destination] = songs }
            return built.songs
        }
    }

    /// The songs of the first albums, from the server, in their order.
    private static func songs(of albums: [Album], client: SubsonicClient) async -> [Song] {
        var songs: [Song] = []
        for album in albums.prefix(10) { songs += (try? await client.albumSongs(albumID: album.id)) ?? [] }
        return songs
    }

    var isCurrentSongFavorite: Bool {
        player.currentSong.map { player.latest($0).starred } ?? false
    }

    var currentSongAlbum: CarDestination? {
        CarContentPages.album(of: player.currentSong, isOnline: account.client != nil) { [downloads] in
            !(downloads.songsByAlbum[$0]?.isEmpty ?? true)
        }
    }

    // MARK: Covers

    /// Through the app's cover cache: a downloaded cover's file first, else the server's (under the same
    /// key as the phone's rows), else offline whatever the cache already has.
    func cover(_ cover: CarCover, pixels: Int) async -> UIImage? {
        let maxPixel = min(max(pixels, 32), 600)
        let request = ArtworkCache.pixels(size: CGFloat(maxPixel), scale: 1).request
        let client = account.client
        let profileID = account.active?.id.uuidString
        guard let url = OfflineCovers.shared.file(for: cover.id) ?? client?.coverArtURL(cover.id, size: request)
            ?? ArtworkCache.shared.offlineURL(cover.id, size: request, profileID: profileID) else { return nil }
        if let client, let profileID { ArtworkCache.shared.remember(client, profileID: profileID) }
        return await ArtworkCache.shared.image(url: url, maxPixel: maxPixel, cacheOnly: client == nil)
    }

    // MARK: Changes

    func changes() -> AsyncStream<CarChange> {
        let (stream, continuation) = AsyncStream<CarChange>.makeStream()
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
        watch()
        // The car has connected: the app may have no window and nobody signed in yet.
        Task { _ = try? await prepare() }
        return stream
    }

    private func send(_ change: CarChange) {
        for listener in listeners.values { listener.yield(change) }
    }

    /// What `.library` follows besides the downloads: Home's switch and keys, and the playlists' order
    /// (the saved library has its own notice, `LibraryCache.didChange`).
    private struct LibraryMark: Equatable {
        var pinnedIDs: Set<String>
        var showsPinned: Bool
        var playlistOrder: CarPlaylistOrder
    }

    private var currentLibraryMark: LibraryMark {
        LibraryMark(
            pinnedIDs: PinnedPlaylistsModel(defaults: defaults).ids,
            showsPinned: defaults.bool(forKey: PinnedPlaylistsModel.showOnHomeKey),
            playlistOrder: playlistOrder
        )
    }

    /// The phone's Library sort and this account's playlist plays (D385): the same setting, in the same
    /// process, so the car's lists follow the phone's.
    private var playlistOrder: CarPlaylistOrder {
        CarPlaylistOrder(
            sort: LibrarySort.stored(in: defaults),
            plays: PlaylistPlays.dates(account: account.active?.accountKey.mark, defaults: defaults)
        )
    }

    /// Watched for as long as the app runs, once a car has connected.
    private func watch() {
        guard !isWatching else { return }
        isWatching = true
        sentState = state
        libraryMark = currentLibraryMark
        let account = account
        let player = player
        let downloads = downloads
        Task { [weak self] in
            let connection = Observations {
                "\(account.state)|\(account.client != nil)|\(account.approval != nil)|\(account.active?.accountKey.mark ?? "")"
            }
            for await _ in connection { self?.connectionChanged(mayGoOffline: true) }
        }
        Task { [weak self] in
            for await _ in Observations({ downloads.downloadedIDs }) { self?.libraryChanged() }
        }
        Task { [weak self] in
            for await _ in Observations({ "\(player.currentSong?.id ?? "")|\(player.currentSong?.starred ?? false)" }) {
                self?.send(.song)
            }
        }
        Task { [weak self] in
            for await _ in Observations({ player.queue.map(\.id) }) { self?.send(.queue) }
        }
        Task { [weak self] in
            // The saved library is written by the window's sync (or removed by a sign-out).
            for await _ in NotificationCenter.default.notifications(named: LibraryCache.didChange) {
                self?.libraryChanged()
            }
        }
        Task { [weak self] in
            // The switch and keys are written by Home and the menus.
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification) {
                guard let self else { return }
                let mark = currentLibraryMark
                if mark != libraryMark {
                    libraryMark = mark
                    libraryChanged()
                }
            }
        }
    }

    /// The account changed: the root again if the state did; online and offline (both ready) only
    /// refill the pages, so the driver keeps their place. `mayGoOffline` (the account's own change, never
    /// `prepare`'s, which would start itself again): out of reach with downloads and a car connected, to them.
    private func connectionChanged(mayGoOffline: Bool = false) {
        let now = state
        if mayGoOffline, account.state == .serverUnreachable, account.hasAnythingOffline, !listeners.isEmpty {
            Task { _ = try? await prepare() }
        }
        guard now != sentState else { return }
        let before = sentState
        sentState = now
        if case .ready = before, case .ready = now {
            libraryChanged()
        } else {
            send(.state)
        }
    }

    /// Once for several changes close together (a download run finishes songs one after another).
    private func libraryChanged() {
        pendingLibrary?.cancel()
        pendingLibrary = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            send(.library)
        }
    }
}
