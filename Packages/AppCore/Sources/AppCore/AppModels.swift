import HubKit
import ImportKit
import PlaybackKit
import SubsonicKit
#if os(iOS)
import SharedKit
import UIKit
#endif

/// The app's models, made and joined once at launch (M2): what `NavinxApp.init` did, in the same order, so
/// the iPhone and the Mac start the same way. The account comes from the app, whose debug builds' test
/// hooks may make their own (and reset settings first: everything here is made after it). What is the
/// iPhone's alone (the car, the icon, the test hooks) stays in its app.
public final class AppModels {
    public let account: AccountModel
    public let toasts: ToastCenter
    public let player: PlayerModel
    /// The lock screen and the audio session (on the Mac: Now Playing and the media keys). Nothing reads it;
    /// it lives as long as the app.
    public let systemMedia: SystemMediaBridge
    public let recommendations: RecommendationModel
    public let downloads: DownloadModel
    /// Settings → Storage's Smart Downloads (C37).
    public let smartDownloads: SmartDownloads
    public let appearance: AppearanceModel
    /// Wi-Fi or mobile data, for the streaming quality. Nothing reads it; it lives as long as the app.
    public let network: NetworkMonitor
    /// The equalizer bars' levels for the queue's next songs (C20). Nothing reads it but the bars.
    public let levels: LevelPreloader
    /// Pages asked from Spotlight, Siri, Shortcuts, quick actions and links (C39).
    public let navigator: AppNavigator
    /// The import's one-time offer after a first sign-in (C75).
    public let importOffer: ImportOffer

    public init(account: AccountModel) {
        let player = PlayerModel()
        let recommendations = RecommendationModel()
        let downloads = DownloadModel()
        let toasts = ToastCenter()
        // After the test hooks, which may reset its switch.
        let smartDownloads = SmartDownloads(downloads: downloads)
        player.onListen = {
            recommendations.handle($0)
            smartDownloads.handle($0)
        }
        player.localFile = { downloads.localFile(for: $0) }
        player.offlineSongs = { downloads.offlineSongs }
        player.favouriteGenres = { recommendations.data.topGenres($0) }
        downloads.onMessage = { toasts.show($0) }
        // A removed file lined up as the next song: lined up again from the server (or not, offline).
        downloads.onFilesRemoved = { player.refreshTranscoding() }
        // A song that finished downloading while it was lined up next as a stream: from its file (N125).
        downloads.onSongDownloaded = { player.songDownloaded($0) }
        player.onQueueTaken = { toasts.show("Picked up from another device") }
        account.hasDownloads = { DownloadModel.hasDownloads(profileID: $0) }
        account.removeDownloads = { id in
            if downloads.profileID == id { downloads.removeAll() }
            DownloadModel.removeDownloads(profileID: id)
        }
        // Keychain items an earlier build left under another service, removed on every launch (D116). On a
        // Mac only the first-launch clear of the app's own service (`KeychainTidy`).
        KeychainTidy.run()
        // Made at every launch: iOS hands a finished background session back through the app delegate, a
        // Mac never relaunches the app for one (M0).
        BackgroundDownloader.shared.start()
        // After the test hooks, which may reset its keys.
        let appearance = AppearanceModel.shared
        let network = NetworkMonitor()
        player.isOnMobileData = { network.isOnMobileData }
        network.onChange = { player.refreshTranscoding() }
        // Leaving home Wi-Fi with the app open: off the LAN address that no longer answers. Any new path
        // (or one back after none): fresh connections, and a song that failed for the network's sake is
        // loaded again (C68, D225).
        player.isNetworkAvailable = { network.isConnected }
        network.onPathChange = {
            account.networkChanged()
            player.networkReturned()
        }
        // No network path at all, and the player's streams' answers: the account's watch on the server (C73).
        network.onConnectedChange = { account.networkPathChanged(hasPath: $0) }
        let answers = account.answerSink
        StreamAnswers.observe { url, status, failure in answers.report(url, status: status, failure: failure) }
        // Smart Downloads (C37): Wi-Fi only, after the user's own downloads, a catch-up at every connection.
        smartDownloads.allowsNetwork = { network.allowsAutomaticDownloads }
        smartDownloads.currentSongID = { player.currentSong?.id }
        downloads.allowsAutomatic = { smartDownloads.mayDownload }
        downloads.keepsAutomatic = { smartDownloads.isEnabled }
        downloads.onConnect = { smartDownloads.connected() }
        downloads.onProfileChange = { smartDownloads.serverChanged() }
        downloads.onPlaylistChanged = { smartDownloads.playlistChanged(songs: $0, old: $1) }
        network.onAutomaticDownloadsChange = { smartDownloads.networkChanged() }
        // The own engine's song heads fetched ahead (N89, D368), by what the network allows.
        player.preloads.network = { network.preloadNetwork }
        network.onPreloadNetworkChange = { player.preloads.networkChanged() }
        account.onMessage = { toasts.show($0) }
        // A streamed song waiting long for its sound, or a request answered late: one toast, then quiet for
        // ten minutes (C76).
        let slowConnection = SlowConnectionWatch(
            situation: { SlowConnectionWatch.situation(account: account, network: network) },
            show: { toasts.show(SlowConnectionWatch.message, systemImage: SlowConnectionWatch.symbol) }
        )
        account.onAnswered = { slowConnection.requestAnswered(after: $0, at: $1) }
        player.onAudioWait = { slowConnection.audioWait($0) }
        // A song that stopped for a reason of its own (N108, D406): told only with the app's window in front, as
        // the slow connection's notice; the lock screen and the car show it paused.
        player.onSongFailed = { failure in
            guard AppPresence.hasActiveWindow else { return }
            toasts.show(failure.message)
        }
        // The hub's session ends with the sign-in; a profile's key id goes with the profile.
        account.onSignOut = { Task { await HubSessions.shared.dropAll() } }
        account.forgetKey = { AppKey.forget(profileID: $0) }
        // The import (C75): its offer after an account's first sign-in here; a removed profile's Missing
        // Music lists go with it (a sign-out keeps them).
        let importOffer = ImportOffer()
        account.onFirstSignIn = { importOffer.signedInFirstTime($0) }
        account.onProfileRemoved = {
            MissingMusicModel.store.remove(profileID: $0)
            MissingSent().remove(profileID: $0)
        }
        network.start()
        self.account = account
        self.toasts = toasts
        self.player = player
        self.recommendations = recommendations
        self.downloads = downloads
        self.smartDownloads = smartDownloads
        self.appearance = appearance
        self.network = network
        self.importOffer = importOffer
        levels = LevelPreloader(player: player, client: { account.client }, profile: { account.active?.id })
        systemMedia = SystemMediaBridge.forApp(player: player, account: account)
        // The Home Screen widgets' snapshot (C40), after the bridge: it chains the player's hook.
        WidgetSnapshotWriter(player: player, account: account)?.install()
        // Siri, Shortcuts, Spotlight and the icon's quick actions reach these same models, with or without
        // a window (C39): registered before anything can run an intent.
        navigator = AppNavigator.shared
        IntentServices(
            account: account, player: player, downloads: downloads, toasts: toasts, navigator: AppNavigator.shared
        ).register()
        #if os(iOS)
        // Play from headphones or the car that started the app itself, with no window (N125): made ready as for Siri's
        // Resume, with the time a sign-in takes. The player then plays, unless a later command called it off (N127).
        // (macOS doesn't start a closed app for a media key.)
        systemMedia.playFromNothing = {
            let time = UIApplication.shared.beginBackgroundTask(withName: "Play")
            await IntentServices.shared?.bringLastSong { player.isStartWanted }
            UIApplication.shared.endBackgroundTask(time)
        }
        #endif
    }
}
