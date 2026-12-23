@testable import AppCore
import Foundation
import PlaybackKit
import SharedKit
import SubsonicKit
import Testing
@testable import Navinx

// C71 part D: what the join added to the car's content: Now Playing's shuffle and repeat, the playing
// song's album, and the saved library's change notice. No server, no car, nothing plays.

@Suite("Car join")
@MainActor
struct CarJoinTests {
    // MARK: Now Playing's shuffle and repeat, through the content

    @Test func shuffleAndRepeatChangeThePlayersModesOnceEach() async throws {
        let (content, player) = Self.content()
        let shuffled = player.isShuffled
        let repeatMode = player.repeatMode
        try await content.perform(.toggleShuffle)
        #expect(player.isShuffled == !shuffled)
        try await content.perform(.cycleRepeat)
        #expect(player.repeatMode == repeatMode.next)
        try await content.perform(.toggleShuffle)
        #expect(player.isShuffled == shuffled)
    }

    // MARK: The album line

    @Test func theAlbumLineOpensThePlayingSongsAlbumWhenItCan() {
        var song = Song(id: "s", title: "S")
        song.albumID = "a"
        #expect(CarContentPages.album(of: song, isOnline: true, hasDownloads: { _ in false }) == .album(id: "a"))
        // Offline, only with a song of it downloaded (its page lists those).
        #expect(CarContentPages.album(of: song, isOnline: false, hasDownloads: { $0 == "a" }) == .album(id: "a"))
        #expect(CarContentPages.album(of: song, isOnline: false, hasDownloads: { _ in false }) == nil)
        song.albumID = nil
        #expect(CarContentPages.album(of: song, isOnline: true, hasDownloads: { _ in true }) == nil)
        song.albumID = ""
        #expect(CarContentPages.album(of: song, isOnline: true, hasDownloads: { _ in true }) == nil)
        #expect(CarContentPages.album(of: nil, isOnline: true, hasDownloads: { _ in true }) == nil)
    }

    @Test func nothingPlayingHasNoAlbumLine() {
        #expect(Self.content().content.currentSongAlbum == nil)
    }

    // MARK: The saved library's notice

    @Test func theCacheCountsItsChangesAndSaysSo() async {
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "CarJoin-\(UUID().uuidString)"))
        let snapshot = LibrarySnapshot(savedAt: .now, artists: [], latestAlbums: [], playlists: [], allAlbums: [], allSongs: [])
        #expect(cache.version == 0)
        await confirmation(expectedCount: 1...) { noticed in
            let observer = NotificationCenter.default.addObserver(forName: LibraryCache.didChange, object: nil, queue: nil) { _ in
                noticed()
            }
            await cache.save(snapshot, key: "p")
            NotificationCenter.default.removeObserver(observer)
        }
        #expect(cache.version == 1)
        await cache.claim(key: "p", account: "one")
        #expect(cache.version == 2)
        // The same account again changes nothing.
        await cache.claim(key: "p", account: "one")
        #expect(cache.version == 2)
        // A save begun before a clear doesn't write, so it isn't a change.
        let generation = cache.generation
        cache.remove(key: "p")
        #expect(cache.version == 3)
        await cache.save(snapshot, key: "p", generation: generation)
        #expect(cache.version == 3)
        cache.removeAll()
        #expect(cache.version == 4)
    }

    /// The content on models of its own: nobody signed in, the player's choices in a suite of their own.
    private static func content() -> (content: CarContentModel, player: PlayerModel) {
        let name = "CarJoinTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let folder = URL.temporaryDirectory.appending(path: name)
        let account = AccountModel(store: ProfileStore(defaults: defaults, secrets: InMemorySecretStore()))
        let player = PlayerModel(defaults: defaults, queueFile: folder.appending(path: "queue.json"))
        let downloads = DownloadModel(root: folder.appending(path: "Downloads"), defaults: defaults, offlineCovers: OfflineCovers())
        let services = IntentServices(
            account: account, player: player, downloads: downloads, toasts: ToastCenter(), navigator: AppNavigator.shared
        )
        let recommendations = RecommendationModel(file: folder.appending(path: "recommendations.json"), defaults: defaults)
        return (CarContentModel(services: services, recommendations: recommendations, defaults: defaults), player)
    }
}
