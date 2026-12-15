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
    /// C104 (`-UITestDumpCover`): where now playing's backdrop is drawn beside the app, in the window, as its page
    /// last drew it; nil while it isn't shown.
    @MainActor static var playerBackdrop: CGRect?
    /// `-UITestPaintHosts` (C104, for films): the containers' own backgrounds in loud colours (the window red, the
    /// root's view green, the tabs' holder cyan, their host magenta), so a frame that leaves one bare shows which.
    static let paintsHosts = ProcessInfo.processInfo.arguments.contains("-UITestPaintHosts")

    @MainActor
    static func foldIfAsked(player: PlayerModel, chrome: DuoChrome) async {
        let arguments = ProcessInfo.processInfo.arguments
        let reverses = arguments.contains("-UITestDuoFoldReverse")
        guard reverses || arguments.contains("-UITestDuoFoldCycle") else { return }
        while player.currentSong == nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        // `-UITestDuoFoldReverse` (C103, for films): 5 s after the song is there, the mini-player's fold (or, with the
        // page scrolled and the circle out, its unfold) is turned round a quarter of a second in; 3 s later it runs
        // whole, and 3 s after that its way back is turned round the same way, then runs whole.
        if reverses {
            try? await Task.sleep(for: .seconds(5))
            let startsFolded = chrome.isFolded
            func away() { if startsFolded { chrome.unfold() } else { chrome.fold() } }
            func back() { if startsFolded { chrome.fold() } else { chrome.unfold() } }
            let steps: [(wait: Double, move: () -> Void)] = [(0, away), (0.25, back), (3, away), (3, back), (0.25, away), (3, back)]
            for step in steps {
                try? await Task.sleep(for: .seconds(step.wait))
                if Task.isCancelled { return }
                step.move()
            }
            return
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
        // C103: with `-UITestProbeNow` the per-frame logs (`-UITestDumpTabs`, `-UITestDumpTitles`) run from the
        // launch, for a walk by hand or by a UI test rather than this cycle.
        if arguments.contains("-UITestProbeNow") { TitleProbe.startIfAsked() }
        guard cycles || arguments.contains("-UITestOpenPlayer") else { return }
        while player.currentSong == nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .seconds(2))
        dumpTitlesIfAsked("rest-full")
        TitleProbe.startIfAsked()
        nowPlaying.open()
        guard cycles else { return }
        for step in 0..<3 {
            try? await Task.sleep(for: .seconds(3))
            dumpTitlesIfAsked(step.isMultiple(of: 2) ? "rest-split" : "rest-full")
            if step.isMultiple(of: 2) { nowPlaying.close() } else { nowPlaying.open() }
        }
    }

    /// `-UITestDumpTitles` (C98): every view drawing the word "Navinx" (a label's text, a text layer's string,
    /// or an accessibility label), with its class, its holders and its frame in the window, logged under `tag`.
    @MainActor
    static func dumpTitlesIfAsked(_ tag: String) {
        guard ProcessInfo.processInfo.arguments.contains("-UITestDumpTitles") else { return }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            func visit(_ view: UIView) {
                let text = (view as? UILabel)?.text ?? (view.layer as? CATextLayer)?.string as? String
                if text == "Navinx" || (text == nil && view.accessibilityLabel == "Navinx") {
                    var chain: [String] = []
                    var holder = view.superview
                    while let current = holder, chain.count < 14 {
                        chain.append("\(type(of: current))\(current.isHidden ? "(h)" : "")\(current.alpha < 0.99 ? "(a\(current.alpha))" : "")")
                        holder = current.superview
                    }
                    let frame = view.convert(view.bounds, to: window)
                    // C99: the traits and the window's size and safe area, which decide how the bar lays its title out.
                    let traits = view.traitCollection
                    let insets = window.safeAreaInsets
                    NSLog("TitleDump %@ win=%@ %@ hidden=%d alpha=%.2f frame=%@ size=%@ h=%d v=%d insets=%.0f,%.0f,%.0f,%.0f chain=%@",
                          tag, "\(type(of: window))", "\(type(of: view))", view.isHidden ? 1 : 0, view.alpha,
                          NSCoder.string(for: frame), NSCoder.string(for: window.bounds.size),
                          traits.horizontalSizeClass.rawValue, traits.verticalSizeClass.rawValue,
                          insets.top, insets.left, insets.bottom, insets.right, chain.joined(separator: " < "))
                }
                view.subviews.forEach(visit)
            }
            visit(window)
        }
    }

    /// C99: with `-UITestDumpTitles`, every frame the "Navinx" labels' drawn frames (presentation layers, in the
    /// window) and the split's value are logged as `TitleFrame` lines whenever one changes.
    @MainActor
    final class TitleProbe: NSObject {
        private static var probe: TitleProbe?
        private var link: CADisplayLink?
        private var last = ""

        static func startIfAsked() {
            let arguments = ProcessInfo.processInfo.arguments
            guard probe == nil, arguments.contains("-UITestDumpTitles") || arguments.contains("-UITestDumpTabs")
                    || arguments.contains("-UITestDumpCover") else { return }
            let probe = TitleProbe()
            let link = CADisplayLink(target: probe, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            probe.link = link
            self.probe = probe
        }

        private var lastTabs = ""

        /// A tab button's name: its label's text, or its symbol's.
        private static func tabName(_ button: UIView) -> String {
            var found: String?
            func visit(_ view: UIView) {
                guard found == nil else { return }
                if let label = view as? UILabel, let text = label.text, !text.isEmpty { found = text; return }
                if let image = (view as? UIImageView)?.image, let range = image.description.range(of: #"system: [^)]+"#, options: .regularExpression) {
                    found = String(image.description[range].dropFirst(8))
                    return
                }
                view.subviews.forEach(visit)
            }
            visit(button)
            return found ?? "?"
        }

        /// C100: with `-UITestDumpTabs`, every frame each tab's drawn centre (presentation layers, in the window), by
        /// its label, the first visible button of each, as `TabFrame` lines whenever one changes.
        private func logTabs(in windows: [UIWindow]) {
            var parts: [String] = []
            // C103: where UIKit has each tab laid out (no transforms, the train's own left out), beside where it's drawn.
            var laidOut: [String] = []
            var icons: [String] = []
            var seen: Set<String> = []
            for window in windows {
                guard let space = window.layer.presentation() else { continue }
                func visit(_ view: UIView) {
                    guard !view.isHidden, view.alpha > 0.01 else { return }
                    if view is UIControl, String(describing: type(of: view)) == "_UITabButton" {
                        let name = Self.tabName(view)
                        guard !seen.contains(name) else { return }
                        seen.insert(name)
                        let drawn = view.layer.presentation() ?? view.layer
                        let frame = drawn.convert(drawn.bounds, to: space)
                        parts.append(String(format: "%@ %.1f,%.1f", name, frame.midX, frame.midY))
                        let rest = SplitTrain.layoutCentre(view, in: window)
                        laidOut.append(String(format: "%.1f,%.1f", rest.x, rest.y))
                        // The icon itself (the button's middle isn't the icon's where its name stands beside it), and
                        // how much of its name shows.
                        var icon: UIView?, title: UIView?
                        func find(_ sub: UIView) {
                            if icon == nil, sub is UIImageView, !sub.isHidden { icon = sub }
                            if title == nil, sub is UILabel, !sub.isHidden { title = sub }
                            sub.subviews.forEach(find)
                        }
                        find(view)
                        if let icon {
                            let drawnIcon = icon.layer.presentation() ?? icon.layer
                            let at = drawnIcon.convert(drawnIcon.bounds, to: space)
                            icons.append(String(format: "%.1f,%.1f,%.2f", at.midX, at.midY, title?.alpha ?? -1))
                        }
                        return
                    }
                    view.subviews.forEach(visit)
                }
                visit(window)
            }
            // (C104 part 2: while a train runs the icons seen are its pictures, at the cars' places.)
            if let riding = SplitTrain.current?.ridingCentres(), riding.count == icons.count {
                icons = zip(icons, riding).map { old, at in
                    String(format: "%.1f,%.1f,%@", at.x, at.y, String(old.split(separator: ",").last ?? "-1"))
                }
            }
            var bar = ""
            if let tabBar = UIKitTabBar.controller?.tabBar {
                let transform = tabBar.layer.sublayerTransform
                bar = String(format: " bar=%.1fx%.1f s=%.3f", tabBar.bounds.width, tabBar.bounds.height, transform.m11)
            }
            let line = parts.joined(separator: " | ") + String(format: " p=%.3f", DuoSplitChrome.lastProgress) + bar
                + " lay=" + laidOut.joined(separator: ";") + " icon=" + icons.joined(separator: ";")
            guard line != lastTabs else { return }
            lastTabs = line
            NSLog("TabFrame t=%.4f %@", CACurrentMediaTime(), line)
        }

        private var lastCover = ""

        /// C104: with `-UITestDumpCover`, every frame what covers the window, as `CoverFrame` lines whenever one
        /// changes: the window's size and safe area, then each container's drawn frame in it (presentation layers): the
        /// root's view, the tabs' holder and host (`OverTabsStack`), the tab bar controller's view, the pages laid over
        /// the tabs, and now playing's backdrop beside the app as its page draws it (`UITestHooks.playerBackdrop`),
        /// with the split's value. `bare` lists the edges the app's own surfaces don't reach on that frame.
        private func logCover(in windows: [UIWindow]) {
            guard let tabs = UIKitTabBar.controller, let window = tabs.view.window, let space = window.layer.presentation() else { return }
            func drawn(_ view: UIView?) -> String {
                guard let view else { return "-" }
                let layer = view.layer.presentation() ?? view.layer
                let frame = layer.convert(layer.bounds, to: space)
                return String(format: "%.1f,%.1f,%.1f,%.1f", frame.minX, frame.minY, frame.width, frame.height)
            }
            var holder: UIView? = tabs.view
            while let current = holder, !(current.next is OverTabsHolder) { holder = current.superview }
            let host = (holder?.next as? OverTabsHolder)?.tabs?.viewIfLoaded
            let insets = window.safeAreaInsets
            let player = UITestHooks.playerBackdrop
            var bare: [String] = []
            if let player, player.minX < window.bounds.maxX - 0.5 {
                if player.maxX < window.bounds.maxX - 0.5 { bare.append(String(format: "right%.1f", window.bounds.maxX - player.maxX)) }
                if player.minY > 0.5 { bare.append(String(format: "top%.1f", player.minY)) }
                if player.maxY < window.bounds.maxY - 0.5 { bare.append(String(format: "bottom%.1f", window.bounds.maxY - player.maxY)) }
            }
            let line = String(format: "win=%.0fx%.0f safe=%.0f,%.0f,%.0f,%.0f root=%@ holder=%@ host=%@ tabs=%@ pages=%@ player=%@ p=%.3f bare=%@ back=%@",
                              window.bounds.width, window.bounds.height, insets.top, insets.left, insets.bottom, insets.right,
                              drawn(window.rootViewController?.view), drawn(holder), drawn(host), drawn(tabs.view),
                              drawn(tabs.presentedViewController?.viewIfLoaded ?? host?.next.flatMap { ($0 as? UIViewController)?.presentedViewController?.viewIfLoaded }),
                              player.map { String(format: "%.1f,%.1f,%.1f,%.1f", $0.minX, $0.minY, $0.width, $0.height) } ?? "-",
                              DuoSplitChrome.lastProgress, bare.isEmpty ? "-" : bare.joined(separator: "+"),
                              window.backgroundColor == nil ? "none" : "set")
            guard line != lastCover else { return }
            lastCover = line
            NSLog("CoverFrame t=%.4f %@", CACurrentMediaTime(), line)
        }

        @objc private func tick() {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            if ProcessInfo.processInfo.arguments.contains("-UITestDumpTabs") { logTabs(in: windows) }
            if ProcessInfo.processInfo.arguments.contains("-UITestDumpCover") { logCover(in: windows) }
            guard ProcessInfo.processInfo.arguments.contains("-UITestDumpTitles") else { return }
            var parts: [String] = []
            for window in windows {
                guard let space = window.layer.presentation() else { continue }
                func visit(_ view: UIView) {
                    guard !view.isHidden else { return }
                    if let label = view as? UILabel, label.text == "Navinx" {
                        let drawn = label.layer.presentation() ?? label.layer
                        let frame = drawn.convert(drawn.bounds, to: space)
                        let holder = label.superview.map { "\(type(of: $0))" } ?? "-"
                        parts.append(String(format: "%@ %.1f,%.1f %.1fx%.1f a=%.2f", holder, frame.minX, frame.minY,
                                            frame.width, frame.height, drawn.opacity))
                    }
                    view.subviews.forEach(visit)
                }
                visit(window)
            }
            let line = parts.joined(separator: " | ") + String(format: " p=%.3f", DuoSplitChrome.lastProgress)
            guard line != last else { return }
            last = line
            NSLog("TitleFrame t=%.3f %@", CACurrentMediaTime(), line)
        }
    }

    /// `-UITestHingeThen <posture>` (C83): once now playing is open, the faked posture changes to that one, back,
    /// and to it again (3 s, 4 s, 4 s), so a film shows the player carried across a fold and an unfold.
    @MainActor
    static func changeHingeIfAsked(nowPlaying: PlayerOpening, hinge: Binding<HingePosture>) async {
        guard let then = HingePosture.launchArgument("-UITestHingeThen") else { return }
        let first = HingePosture.launchArgument("-UITestHinge") ?? hinge.wrappedValue
        while !nowPlaying.isPresented {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        for (wait, posture) in [(3, then), (4, first), (4, then)] {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            NSLog("UITestHingeThen: %@", String(describing: posture))
            withTransaction(\.disablesAnimations, true) { hinge.wrappedValue = posture }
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
