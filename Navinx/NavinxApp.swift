import DeviceIdentity
import HubKit
import ImportKit
import PlaybackKit
import SwiftUI
import SubsonicKit
import SharedKit
import Synchronization

@main
struct NavinxApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var account: AccountModel
    @State private var toasts: ToastCenter
    @State private var player: PlayerModel
    /// The lock screen and the audio session. Nothing reads it; it lives as long as the app.
    @State private var systemMedia: SystemMediaBridge
    @State private var recommendations: RecommendationModel
    @State private var downloads: DownloadModel
    /// Settings → Storage's Smart Downloads (C37).
    @State private var smartDownloads: SmartDownloads
    @State private var appearance: AppearanceModel
    /// Wi-Fi or mobile data, for the streaming quality. Nothing reads it; it lives as long as the app.
    @State private var network: NetworkMonitor
    /// The equalizer bars' levels for the queue's next songs (C20). Nothing reads it but the bars.
    @State private var levels: LevelPreloader
    /// Pages asked from Spotlight, Siri, Shortcuts, quick actions and links (C39).
    @State private var navigator = AppNavigator.shared
    /// The import's one-time offer after a first sign-in (C75).
    @State private var importOffer: ImportOffer

    init() {
        #if DEBUG
        let account = UITestHooks.makeAccountModel() ?? AccountModel(devices: .live, dropTiming: .standard)
        #else
        // A server that stops answering while signed in switches to the downloads by itself (C73).
        let account = AccountModel(devices: .live, dropTiming: .standard)
        #endif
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
        player.onQueueTaken = { toasts.show("Picked up from another device") }
        account.hasDownloads = { DownloadModel.hasDownloads(profileID: $0) }
        account.removeDownloads = { id in
            if downloads.profileID == id { downloads.removeAll() }
            DownloadModel.removeDownloads(profileID: id)
        }
        // Keychain items an earlier build left under another service, removed on every launch (D116).
        KeychainTidy.run()
        BackgroundDownloader.shared.start()
        // After the test hooks, which may reset its keys.
        _appearance = State(initialValue: AppearanceModel.shared)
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
        account.onMessage = { toasts.show($0) }
        // A streamed song waiting long for its sound, or a request answered late: one toast, then quiet for
        // ten minutes (C76).
        let slowConnection = SlowConnectionWatch(
            situation: { SlowConnectionWatch.situation(account: account, network: network) },
            show: { toasts.show(SlowConnectionWatch.message, systemImage: SlowConnectionWatch.symbol) }
        )
        account.onAnswered = { slowConnection.requestAnswered(after: $0, at: $1) }
        player.onAudioWait = { slowConnection.audioWait($0) }
        // The hub's session ends with the sign-in; a profile's key id goes with the profile.
        account.onSignOut = { Task { await HubSessions.shared.dropAll() } }
        account.forgetKey = { AppKey.forget(profileID: $0) }
        // The import (C75): its offer after an account's first sign-in here; a removed profile's Missing
        // Music lists go with it (a sign-out keeps them).
        let importOffer = ImportOffer()
        account.onFirstSignIn = { importOffer.signedInFirstTime($0) }
        account.onProfileRemoved = { MissingMusicModel.store.remove(profileID: $0) }
        _importOffer = State(initialValue: importOffer)
        network.start()
        _network = State(initialValue: network)
        _downloads = State(initialValue: downloads)
        _smartDownloads = State(initialValue: smartDownloads)
        _toasts = State(initialValue: toasts)
        _recommendations = State(initialValue: recommendations)
        _account = State(initialValue: account)
        _player = State(initialValue: player)
        _levels = State(initialValue: LevelPreloader(
            player: player, client: { account.client }, profile: { account.active?.id }
        ))
        _systemMedia = State(initialValue: SystemMediaBridge.forApp(player: player, account: account))
        // The Home Screen widgets' snapshot (C40), after the bridge: it chains the player's hook.
        WidgetSnapshotWriter(player: player, account: account)?.install()
        // Siri, Shortcuts, Spotlight and the icon's quick actions reach these same models, with or without
        // a window (C39): registered before anything can run an intent.
        IntentServices(
            account: account, player: player, downloads: downloads, toasts: toasts, navigator: AppNavigator.shared
        ).register()
        // The car's content (C71), before the car can connect: the app's own models, as the intents'
        // (debug builds: the stand-in's fixed rows when launched with `-CarStandIn`).
        CarContentHost.live = CarContentHost.standIn
            ?? IntentServices.shared.map { CarContentModel(services: $0, recommendations: recommendations) }
        #if DEBUG
        Task { await UITestHooks.dumpCarContentIfAsked() }
        Task { await UITestHooks.dropServerIfAsked(account: account) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if DEBUG
                .background { UITestOrientation() }
                #endif
                .environment(account)
                .environment(toasts)
                .environment(player)
                .environment(recommendations)
                .environment(downloads)
                .environment(smartDownloads)
                .environment(importOffer)
                .environment(appearance)
                .environment(network)
                .environment(navigator)
                .environment(\.levelMeter, levels.meter)
                .appAppearance(appearance)
                // Tried on every return to the app until iOS takes it (C54 part 4).
                .task(id: scenePhase) {
                    if scenePhase == .active { await AppIconModel.shared.retireRemovedIcon() }
                }
        }
    }
}

#if DEBUG
/// Launch arguments for `NavinxUITests` only (debug builds):
/// - `-UITestReset`: start signed out with no saved servers or downloads, Settings' choices at
///   their defaults, and no equalizer levels kept (C20).
/// - `-UITestUnreachable`: every request fails as "cannot connect", after 1.5 s, so the
///   connecting and unreachable screens can be shown without taking the server down.
/// - `-UITestOpenPlayer`: now playing opens once the mini-player has its song (C30: pictures of the
///   Duo's displays, where XCUITest's own pictures come out black). `-UITestPlayerCycle`: it opens, closes,
///   opens and closes again, 3 s apart, for films of the motion.
/// - `-UITestFakeTranslation`: lyrics are "translated" by a stand-in into French, on from the start
///   (C38: the simulator can't translate); `-UITestLyricsPage`: now playing opens on its lyrics page.
/// - `-UITestDuoFoldCycle`: on a display with the Duo's side rail, the mini-player folds, unfolds, folds
///   and unfolds, 3 s apart, as a page scrolled down and back would (C30 bug 19's films).
/// - `-UITestStillVolume`: now playing's volume row draws a still copy of the dressed bar at 60% in place
///   of Apple's slider, which the simulator doesn't draw (C67: the store's pictures).
/// - `-UITestServerDrop <after> <for>`: once signed in, every request of the account's fails as "cannot
///   connect" from `<after>` seconds on, for `<for>` seconds (C73: the server dropping while the app runs,
///   without touching a server). The streams' own feed isn't touched.
/// - `-UITestSlowServer <seconds>`: every answer to the account's requests comes this many seconds late
///   (C76: the notice of a slow connection). The streams' own feed and a sign-in check's sessions aren't
///   touched.
/// - `-UITestImportOffer`: the import's one-time offer is shown for the signed-in account at once (C75), and
///   a fresh sign-in may show it (other UI-test runs never see it).
/// - `-CarContentDump`: once signed in, the car's content (C71) is asked for its tabs' pages and the pages
///   one tap under them, and each page's counts are printed and written to `Caches/CarContentDump.txt`
///   (the simulator can't show the car's display). Read-only: nothing plays. No names from the library.
enum UITestHooks {
    static let stillVolume = ProcessInfo.processInfo.arguments.contains("-UITestStillVolume")

    @MainActor
    static func foldIfAsked(player: PlayerModel, chrome: DuoChrome) async {
        guard ProcessInfo.processInfo.arguments.contains("-UITestDuoFoldCycle") else { return }
        while player.currentSong == nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        for step in 0..<4 {
            try? await Task.sleep(for: .seconds(step == 0 ? 2 : 3))
            if step.isMultiple(of: 2) { chrome.fold() } else { chrome.unfold() }
        }
    }

    @MainActor
    static func openPlayerIfAsked(player: PlayerModel, nowPlaying: PlayerOpening) async {
        let arguments = ProcessInfo.processInfo.arguments
        let cycles = arguments.contains("-UITestPlayerCycle")
        guard cycles || arguments.contains("-UITestOpenPlayer") else { return }
        while player.currentSong == nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .seconds(2))
        nowPlaying.open()
        guard cycles else { return }
        for step in 0..<3 {
            try? await Task.sleep(for: .seconds(3))
            if step.isMultiple(of: 2) { nowPlaying.close() } else { nowPlaying.open() }
        }
    }

    /// `-UITestOpenLink <navinx://…>`: the link is handled as if opened, once signed in (C39's look; the
    /// system asks "Open in Navinx?" for `simctl openurl`, and nothing here can answer it).
    @MainActor
    static func openLinkIfAsked(account: AccountModel, navigator: AppNavigator) async {
        guard let text = UserDefaults.standard.string(forKey: "UITestOpenLink"), let url = URL(string: text),
              let destination = NavinxLink.destination(from: url) else { return }
        while account.state != .authenticated && account.state != .offlineMode {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        navigator.open(destination)
    }

    @MainActor
    static func dumpCarContentIfAsked() async {
        guard ProcessInfo.processInfo.arguments.contains("-CarContentDump"),
              let account = IntentServices.shared?.account, let content = CarContentHost.live else { return }
        // The window signs in; the car's content is asked only after, so the two don't race.
        let deadline = ContinuousClock.now + .seconds(60)
        while account.state != .authenticated && account.state != .offlineMode, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let limits = CarLimits(items: 500, sections: 50, screensLeft: 4)
        var lines = ["CarContentDump state=\(content.state) tabs=\(content.tabs().count)"]
        var under: [CarDestination] = []
        var kindsTaken: Set<String> = []
        func record(_ label: String, _ page: CarPage) {
            let rows = page.sections.flatMap(\.rows)
            let opens = rows.filter { if case .open = $0.action { true } else { false } }.count
            let empty = rows.isEmpty ? " EMPTY(\(page.emptyText ?? "no text"))" : ""
            lines.append("CarContentDump \(label): sections=\(page.sections.count) rows=\(rows.count) "
                + "open=\(opens) play=\(rows.count - opens) covers=\(rows.filter { $0.cover != nil }.count)\(empty)")
            for case .open(let destination) in rows.map(\.action) {
                let kind = carLabel(destination)
                // One album, playlist and artist each; every list (New's sections, Albums, Artists, Liked, Downloaded).
                guard !under.contains(destination), !kindsTaken.contains(kind) else { continue }
                if ["album", "playlist", "artist"].contains(kind) { kindsTaken.insert(kind) }
                under.append(destination)
            }
        }
        for tab in content.tabs() {
            record("tab \(tab.title)", await content.page(tab.destination, limits: limits))
        }
        for destination in under {
            record("under \(carLabel(destination))", await content.page(destination, limits: limits.deeper))
        }
        lines.append("CarContentDump done state=\(content.state)")
        let text = lines.joined(separator: "\n")
        print(text)
        try? Data((text + "\n").utf8).write(to: URL.cachesDirectory.appending(path: "CarContentDump.txt"))
    }

    /// A destination named without its library names (ids stand for an album, playlist or artist).
    private static func carLabel(_ destination: CarDestination) -> String {
        switch destination {
        case .album: "album"
        case .playlist: "playlist"
        case .artist: "artist"
        case .newSection(let title): "new section \(title)"
        case .albums(let letter): "albums" + (letter.map { " \($0)" } ?? "")
        case .artists(let letter): "artists" + (letter.map { " \($0)" } ?? "")
        default: "\(destination)"
        }
    }

    static func makeAccountModel() -> AccountModel? {
        let arguments = ProcessInfo.processInfo.arguments
        if ServerDropTransport.asked != nil {
            return AccountModel(transport: ServerDropTransport(), devices: .live, dropTiming: .standard)
        }
        if let delay = SlowServerTransport.asked {
            return AccountModel(transport: SlowServerTransport(delay: delay), devices: .live, dropTiming: .standard)
        }
        guard arguments.contains("-UITestReset") || arguments.contains("-UITestUnreachable") else { return nil }
        let store = ProfileStore()
        if arguments.contains("-UITestReset") {
            store.clearActive()
            store.savedProfiles.forEach(store.delete)
            DownloadStore.removeEverything()
            WidgetStore.shared?.clear()
            resetSettings()
            KeychainTidy.run()
            try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "Levels"))
        }
        guard arguments.contains("-UITestUnreachable") else {
            return AccountModel(store: store, devices: .live, dropTiming: .standard)
        }
        return AccountModel(store: store, transport: UnreachableTransport())
    }

    /// Settings' own choices back to their defaults (C11), so every walk starts from the same place.
    private static func resetSettings() {
        let keys = [
            ReplayGainSettings.modeKey, ReplayGainSettings.preampKey, ReplayGainSettings.preventsClippingKey,
            ReplayGainSettings.fallbackKey, TranscodingSettings.enabledKey, TranscodingSettings.wifiBitRateKey,
            TranscodingSettings.mobileBitRateKey, TranscodingSettings.formatKey, AppearanceModel.themeKey,
            AppearanceModel.accentKey, PinnedPlaylistsModel.showOnHomeKey, LyricsSettings.lrclibFallback,
            CrossfadeSettings.secondsKey, FadeSettings.enabledKey, FadeSettings.durationKey,
            RefillSettings.modeKey, RefillSettings.refillCountKey, RefillSettings.lastModeKey,
            PlayerDisplayOptions.showsRatingStars, SmartDownloads.enabledKey, SmartDownloads.answersKey,
            LyricsSettings.translate,
        ]
        keys.forEach(UserDefaults.standard.removeObject)
    }

    /// `-UITestServerDrop`: the failing starts this long after the first sign-in.
    @MainActor
    static func dropServerIfAsked(account: AccountModel) async {
        guard let (after, length) = ServerDropTransport.asked else { return }
        while account.state != .authenticated {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let start = ContinuousClock.now + .seconds(after)
        ServerDropTransport.window.withLock { $0 = start..<(start + .seconds(length)) }
    }

    /// The app's transport, failing as "cannot connect" while `window` lasts.
    nonisolated struct ServerDropTransport: HTTPTransport {
        static let window = Mutex<Range<ContinuousClock.Instant>?>(nil)
        private let base = URLSessionTransport()

        /// `-UITestServerDrop <after> <for>`, in seconds.
        static var asked: (Double, Double)? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-UITestServerDrop"), arguments.count > index + 2,
                  let after = Double(arguments[index + 1]), let length = Double(arguments[index + 2]) else { return nil }
            return (after, length)
        }

        private var isDown: Bool { Self.window.withLock { $0?.contains(.now) ?? false } }

        func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            if isDown { throw URLError(.cannotConnectToHost) }
            return try await base.get(url, timeout: timeout)
        }

        func post(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            if isDown { throw URLError(.cannotConnectToHost) }
            return try await base.post(url, timeout: timeout)
        }

        func using(_ sessions: LoginSessions) -> any HTTPTransport { base.using(sessions) }
    }

    /// The app's transport, every answer `delay` late: `-UITestSlowServer <seconds>` (C76).
    nonisolated struct SlowServerTransport: HTTPTransport {
        let delay: Duration
        private let base = URLSessionTransport()

        init(delay: Duration) {
            self.delay = delay
        }

        static var asked: Duration? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-UITestSlowServer"), arguments.count > index + 1,
                  let seconds = Double(arguments[index + 1]) else { return nil }
            return .seconds(seconds)
        }

        func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            try await Task.sleep(for: delay)
            return try await base.get(url, timeout: timeout)
        }

        func post(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            try await Task.sleep(for: delay)
            return try await base.post(url, timeout: timeout)
        }

        func using(_ sessions: LoginSessions) -> any HTTPTransport { base.using(sessions) }
    }

    struct UnreachableTransport: HTTPTransport {
        func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
            try await Task.sleep(for: .seconds(1.5))
            throw URLError(.cannotConnectToHost)
        }
    }
}
#endif
