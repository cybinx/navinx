import AppIntents
import Foundation
import PlaybackKit
import SharedKit
import SubsonicKit

/// What Siri, Shortcuts, Spotlight and the icon's quick actions reach the app through (C39): the
/// app's own models, made once in `NavinxApp.init` and registered with `AppDependencyManager`.
@MainActor
public final class IntentServices: IntentActions {
    /// The app's (the scene delegate and the entity queries have no `@Dependency`).
    public private(set) static var shared: IntentServices?

    public let account: AccountModel
    public let player: PlayerModel
    public let downloads: DownloadModel
    public let toasts: ToastCenter
    public let navigator: AppNavigator
    public let readiness: PlaybackReadiness

    public init(account: AccountModel, player: PlayerModel, downloads: DownloadModel, toasts: ToastCenter, navigator: AppNavigator) {
        self.account = account
        self.player = player
        self.downloads = downloads
        self.toasts = toasts
        self.navigator = navigator
        // Only what playing needs: with a window `RootView` has applied (or will apply) the rest itself.
        readiness = PlaybackReadiness(account: account) {
            let now = PlaybackConnection(account)
            PlaybackConnection.apply(
                from: now, to: now, windowless: true, account: account, player: player, downloads: downloads
            )
        }
        // Every later change too while no window is connected (the check's D6): a sign-in that finishes
        // after the request, or offline mode's reconnect, reaches the player and the downloads.
        readiness.applyChange = { old, new in
            PlaybackConnection.apply(
                from: old, to: new, windowless: true, account: account, player: player, downloads: downloads
            )
        }
    }

    /// Makes these the app's, for intents (`@Dependency`) and the scene delegate.
    public func register() {
        Self.shared = self
        AppDependencyManager.shared.add(dependency: self)
        // `SharedKit`'s intents (the widgets' and controls', C40) and its playlist query.
        IntentHost.actions = self
    }

    // MARK: Playing

    /// `SharedKit`'s since C40 (the widgets' intents carry them).
    public typealias Request = PlayRequest
    public typealias Answer = IntentAnswer

    /// Brings the app to "ready to play" (signing in with no window if need be), finds the songs and
    /// plays them. A server out of reach plays what's downloaded, in offline mode (D146).
    public func play(_ request: Request) async throws(Answer) {
        var isOnline: Bool
        /// Out of reach: the downloaded songs, found before going offline (the check's D3).
        var found: [Song]?
        switch await readiness.ensureReady() {
        case .online: isOnline = true
        case .offline: isOnline = false
        case .locked: throw .locked
        case .signedOut: throw .signIn
        case .unreachable(let canGoOffline):
            guard canGoOffline else { throw .unreachable }
            // Offline mode only with something there to play (the check's D3): the app isn't left offline,
            // with its banner, for a request that can't play anyway. Favourites are the server's list.
            if Self.looksOffline(for: request) {
                loadDownloads()
                let downloaded = try await songs(for: request, client: nil)
                guard Self.goesOffline(for: request, downloaded: downloaded) else { throw .unreachable }
                found = downloaded
            } else if !Self.goesOffline(for: request, downloaded: []) {
                throw .unreachable
            }
            guard readiness.goOffline() == .offline else { throw .unreachable }
            isOnline = false
        }
        if request == .resume {
            try await resume()
            return
        }
        let client = isOnline ? account.client : nil
        let songs: [Song]
        if let found {
            songs = found
        } else {
            songs = try await self.songs(for: request, client: client)
        }
        guard !songs.isEmpty else { throw client == nil ? .notDownloaded : .nothingToPlay }
        switch request {
        case .album(_, let shuffle), .artist(_, let shuffle), .playlist(_, let shuffle), .favorites(let shuffle):
            shuffle ? player.playShuffled(songs) : player.playInOrder(songs)
        case .library, .resume:
            player.playShuffled(songs)
        }
        // Siri, the Shortcuts, the widgets and the car starting a playlist: a play of it (D385).
        if case .playlist(let id, _) = request { PlaylistPlays.record(id, profile: account.active) }
    }

    /// The check's D3: whether a request with the server out of reach looks through the downloads before
    /// going offline (Resume plays what's in the player; favourites are the server's list).
    public nonisolated static func looksOffline(for request: Request) -> Bool {
        switch request {
        case .album, .artist, .playlist, .library: true
        case .favorites, .resume: false
        }
    }

    /// The check's D3: whether a request with the server out of reach goes to offline mode: Resume always
    /// (as before), favourites never (they answer "unreachable"), the rest only when `downloaded` (its
    /// songs among the downloads) has some.
    public nonisolated static func goesOffline(for request: Request, downloaded: [Song]) -> Bool {
        switch request {
        case .resume: true
        case .favorites: false
        case .album, .artist, .playlist, .library: !downloaded.isEmpty
        }
    }

    /// The downloads of the account signed in, loaded if nothing has loaded them yet (a request with no
    /// window, before any connection was applied), without changing how they run.
    public func loadDownloads() {
        guard let profileID = account.active?.id.uuidString, downloads.profileID != profileID else { return }
        downloads.activate(profileID: profileID, client: nil, catchesUp: false)
    }

    private func resume() async throws(Answer) {
        await waitForSong()
        guard player.currentSong != nil else { throw .nothingToPlay }
        if !player.isPlaying { player.play() }
    }

    /// The player's song, once it has one: right after a sign-in the kept song may still be on its way.
    private func waitForSong(while isWanted: () -> Bool = { true }) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while player.currentSong == nil, isWanted(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Resume without the playing (N127): signs in, or goes to offline mode, and waits for the kept song. For Play from
    /// headphones or the car, which a later command may call off meanwhile (`isWanted`).
    func bringLastSong(while isWanted: () -> Bool) async {
        switch await readiness.ensureReady() {
        case .online, .offline: break
        case .unreachable(canGoOffline: true):
            guard isWanted(), readiness.goOffline() == .offline else { return }
        case .unreachable, .locked, .signedOut: return
        }
        await waitForSong(while: isWanted)
    }

    /// Online, the server's songs; offline (no client), only the downloaded ones.
    private func songs(for request: Request, client: SubsonicClient?) async throws(Answer) -> [Song] {
        do {
            switch request {
            case .album(let id, _):
                guard let client else { return OfflineLogic.sortedTracks(downloads.songsByAlbum[id] ?? []) }
                return try await client.albumSongs(albumID: id)
            case .playlist(let id, _):
                guard let client else {
                    return (downloads.playlist(id: id)?.songs ?? []).filter { downloads.isDownloaded($0.id) }
                }
                return try await client.playlist(id: id).songs ?? []
            case .artist(let id, _):
                guard let client else {
                    return OfflineLogic.sortedTracks(downloads.offlineSongs.filter { $0.artistID == id })
                }
                // The artist page's Play: the top songs; with none from the server, all of theirs.
                let top = (try? await client.topSongs(artistID: id)) ?? []
                if !top.isEmpty { return top }
                let saved = await SavedLibrary.shared.allSongs().filter { $0.artistID == id }
                if !saved.isEmpty { return saved }
                var songs: [Song] = []
                for album in try await client.artistAlbums(artistID: id) {
                    songs += try await client.albumSongs(albumID: album.id)
                }
                return songs
            case .favorites:
                // The favourites are the server's list (Favorites says the same offline).
                guard let client else { throw Answer.needsServer }
                return try await client.starred().songs
            case .library:
                guard let client else { return downloads.offlineSongs }
                let saved = await SavedLibrary.shared.allSongs()
                return saved.isEmpty ? try await client.randomSongs(size: 500) : saved
            case .resume:
                return []
            }
        } catch let answer as Answer {
            throw answer
        } catch {
            throw .failed
        }
    }

    // MARK: Simple controls (no sign-in: they act on what's in the player)

    public func pause() { player.pause() }
    /// The widget's Next with the app closed starts the app with nothing loaded: it's brought to
    /// "ready to play" first, as Resume is, then goes to the next song, still paused (C47, the
    /// check's E1). With a song loaded it only skips.
    public func next() async {
        if player.currentSong == nil { _ = await readiness.ensureReady() }
        player.skipNext()
    }
    public func previous() { player.skipPrevious() }

    // MARK: Opening pages

    /// The app is coming forward: a page waits for the tabs. Signed out, it says so.
    public func open(_ destination: AppDestination) async throws(Answer) {
        switch await readiness.ensureReady() {
        case .locked: throw .locked
        case .signedOut: throw .signIn
        case .online, .offline, .unreachable: break
        }
        navigator.open(destination)
    }

    // MARK: The widgets (C40)

    public func refreshWidgets() async {
        await WidgetSnapshotWriter.shared?.flush()
    }

    // MARK: Playlists, for `SharedKit`'s `PlaylistQuery` in the app

    /// The saved library's; one it doesn't have yet (made since the last sync, or only downloaded)
    /// from the list the widgets were given, which is where the Playlist widget's choice came from,
    /// else from the server (C47, the check's E2). Playing needs only the ID.
    public func playlists(withIDs ids: [String]) async -> [PlaylistEntity] {
        let saved = await SavedLibrary.shared.lists()?.playlists ?? []
        var known = Dictionary(saved.map { ($0.id, PlaylistEntity($0)) }, uniquingKeysWith: { first, _ in first })
        if ids.contains(where: { known[$0] == nil }) {
            for item in WidgetStore.shared?.read()?.playlists ?? [] where known[item.id] == nil {
                known[item.id] = PlaylistEntity(id: item.id, name: item.name)
            }
        }
        if ids.contains(where: { known[$0] == nil }), let fetched = try? await account.client?.playlists() {
            for playlist in fetched where known[playlist.id] == nil { known[playlist.id] = PlaylistEntity(playlist) }
        }
        return ids.compactMap { known[$0] }
    }

    public func playlists(matching text: String) async -> [PlaylistEntity] {
        var playlists = await SavedLibrary.shared.lists()?.playlists ?? []
        if playlists.isEmpty, let client = account.client, let fetched = try? await client.playlists() {
            playlists = fetched
        }
        return LibraryMatching.rank(playlists, name: \.name, matching: text).map(PlaylistEntity.init)
    }

    public func suggestedPlaylists() async -> [PlaylistEntity] {
        (await SavedLibrary.shared.lists()?.playlists ?? []).map(PlaylistEntity.init)
    }
}
