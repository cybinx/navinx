import AppCore
import HubKit
import ImportKit
import PlaybackKit
import SubsonicKit
import SwiftUI
import SharedKit

/// The root tab bar.
struct MainTabView: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(AppNavigator.self) private var navigator
    @Environment(ImportOffer.self) private var importOffer
    @Environment(SmartDownloads.self) private var smartDownloads
    @Environment(RecommendationModel.self) private var recommendations
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.levelMeter) private var levelMeter
    @State private var selection: MainTab = .home
    @State private var library = LibraryModel()
    @State private var homePath: [LibraryRoute] = []
    @State private var newPath: [LibraryRoute] = []
    @State private var libraryPath: [LibraryRoute] = []
    @State private var searchPath: [LibraryRoute] = []
    /// Settings and the pages that belong to it, over the tabs (C78).
    @State private var overTabsPath: [OverTabsPage] = []
    /// The server's own tab and Search's section (C27, D106): made again for every account, since this
    /// view is (`RootView` gives it the account's id), so nothing of one account reaches another.
    @State private var hub = HubModel()
    /// Check Again by itself, for the Missing Music list (N84, D352). Not in the environment: no page reads it.
    @State private var missingChecker = MissingAutoChecker()
    @State private var hubConnector = HubConnector()
    /// Now playing's open and close, Apple Music's way (C26, D104).
    @State private var nowPlaying = PlayerOpening()
    /// The inner display's full-screen player (C84).
    @State private var fullScreenPlayer = DuoFullScreen()
    @State private var songSheets = SongSheets()
    @State private var playlistSheets = PlaylistSheets()
    @State private var pinnedPlaylists = PinnedPlaylistsModel()
    /// The Duo's side strip, and its mini-player's fold (C17, D78).
    @State private var sideInsets = SideInsets()
    @State private var duoChrome = DuoChrome()
    @State private var hinge = HingePosture.none
    /// The whole window, safe areas included (the Duo's split, C30 bug 17).
    @State private var window: CGSize = .zero
    /// What the window, its strip and the hinge were last reported as while the app was in the background (C104).
    @State private var whileAway = AwayGeometry()

    // The body is built in stages by topic, in the order the modifiers always had (C72: as one chain the
    // compiler gave up on it at iOS 26.0's deployment target).
    var body: some View {
        followingLinks
    }

    /// The tabs.
    private var tabs: some View {
        TabView(selection: $selection) {
            Tab(MainTab.home.title, systemImage: MainTab.home.systemImage, value: .home) {
                HomeView(path: $homePath).expandsTabBarAtTop().shrinksTabBarBesidePlayer().showsToasts()
                    .environment(\.pageBottomRoom, bottomRoom)
            }
            Tab(MainTab.new.title, systemImage: MainTab.new.systemImage, value: .new) {
                NewView(path: $newPath).expandsTabBarAtTop().shrinksTabBarBesidePlayer().showsToasts()
                    .environment(\.pageBottomRoom, bottomRoom)
            }
            // Third, only while the server sends it, with the server's own title and symbol (D107).
            if let tab = hub.tab {
                Tab(tab.title, systemImage: HubSymbol.resolve(tab.symbol), value: MainTab.hub) {
                    HubTabView(model: hub).expandsTabBarAtTop().shrinksTabBarBesidePlayer().showsToasts()
                    .environment(\.pageBottomRoom, bottomRoom)
                }
            }
            Tab(MainTab.library.title, systemImage: MainTab.library.systemImage, value: .library) {
                LibraryView(path: $libraryPath).expandsTabBarAtTop().shrinksTabBarBesidePlayer().showsToasts()
                    .environment(\.pageBottomRoom, bottomRoom)
            }
            Tab(MainTab.search.title, systemImage: MainTab.search.systemImage, value: .search, role: .search) {
                SearchView(path: $searchPath).expandsTabBarAtTop().shrinksTabBarBesidePlayer().showsToasts()
                    .environment(\.pageBottomRoom, bottomRoom)
            }
        }
    }

    /// The tab bar and the mini-player in its accessory.
    private var withTabChrome: some View {
        tabs
        // Scrolling down folds the bar into a circle for the current tab and one for Search, and the
        // mini-player goes inline between them (D74). Apple's own spring and threshold: the bar stays
        // folded on the way up and comes back at the top, as Flutter's does. On the Duo's cover display the
        // rail can't fold, and the system's minimise only faded the accessory out under the app's own fold
        // (C26), so it's off there. Nor does it fold before the mini-player has its song (a first set-up,
        // C30 bug 14): it would fold into the bare circles.
        .tabBarMinimizeBehavior(minimizesOnScroll ? .onScrollDown : .never)
        // What the unfold's flip puts back (C32).
        .onChange(of: minimizesOnScroll, initial: true) { _, minimizes in
            UIKitTabBar.minimizeBehavior = minimizes ? .onScrollDown : .never
        }
        // The Duo's changes on shared paths stay off a phone, which keeps 1.1's (C94).
        .onChange(of: hinge != .none, initial: true) { _, hasHinge in
            UIKitTabBar.isDuo = hasHinge
            // (The Duo's windows take the page's background, C104.)
            if hasHinge { appearance.applyToWindows() }
        }
        // Scrolling any page closes the keyboard (C30 bug 7).
        .scrollDismissesKeyboard(.immediately)
        // Apple's soft fade under every top bar, the large-title pages included (D75). It sits here, not
        // on the full-screen cover below, so the now-playing pages keep the edge hidden as in Flutter.
        .scrollEdgeEffectStyle(.soft, for: .top)
        .tabViewBottomAccessory(isEnabled: showsAccessory) {
            PlayerBar { nowPlaying.open() }
                .environment(\.openLibraryRoute, openInCurrentTab)
                .environment(nowPlaying)
        }
        // With the accessory gone nothing reports the bar's fold; the mini-player reports it again on its return.
        .onChange(of: showsAccessory, initial: true) { _, shows in
            if !shows { UIKitTabBar.accessoryWent() }
        }
        // At the close beside the app, the mini-player slides back in as the app's own copy over the system's
        // accessory, held out of sight until the copy lands (C88).
        .overlay {
            SplitMiniReturnCopy { nowPlaying.open() }
                .environment(nowPlaying)
        }
    }

    /// The tabs, their chrome and what is drawn over them, with Settings and the pages that belong to it laid
    /// over all of it, the tab bar and the mini-player too; a swipe back uncovers both where they were (C78,
    /// D259, `OverTabs.swift`).
    private var withOverTabs: some View {
        // Laid out in the safe area as the tab view was, so what reads it outside (the Duo's strip, the
        // window) reads the same; UIKit's controllers inside take the whole window.
        ZStack {
            OverTabsStack(path: $overTabsPath, root: tabsWithOverlays.modifier(handed(openLibraryRoute: openInCurrentTab))) { first, above in
                OverTabsPages(first: first, above: above) { overTabsPath.removeAll() }
                    .modifier(handed(openLibraryRoute: openOverTabs))
            }
            // (On the Duo the trailing strip is taken in by the app's own frame, which follows the player's edge
            // into it: `SplitNarrowing`, C104 part 2. A phone as in 1.1.)
            .ignoresSafeArea(edges: hinge != .none ? [.top, .bottom, .leading] : .all)
        }
        .environment(\.openOverTabs, openOverTabs)
    }

    /// What the hosting controllers inside `OverTabsStack` are handed (C78).
    private func handed(openLibraryRoute: @escaping (LibraryRoute) -> Void) -> HandedEnvironment {
        HandedEnvironment(
            account: account, toasts: toasts, player: player, recommendations: recommendations, downloads: downloads,
            smartDownloads: smartDownloads, importOffer: importOffer, appearance: appearance, network: network,
            navigator: navigator, levelMeter: levelMeter, library: library, hub: hub, pinnedPlaylists: pinnedPlaylists,
            duoChrome: duoChrome, songSheets: songSheets, playlistSheets: playlistSheets, sideInsets: sideInsets,
            hinge: hinge, openLibraryRoute: openLibraryRoute, openOverTabs: openOverTabs
        )
    }

    /// The tabs with what is drawn over them, all of it under the pages laid over the tabs.
    private var tabsWithOverlays: some View {
        withTabChrome
        // What the mini-player folds into on the Duo's cover display, over the tabs and their rail, so
        // Settings covers it as it covers the rail. Inside the sheets and the environment below, so its
        // capsule's song menu has them as the tabs do.
        .overlay {
            // (Not drawn at all while hidden: an accessibility modifier on this window-sized overlay made it
            // one element over the whole app, and XCUITest found nothing under it hittable.)
            DuoFoldedPlayerBar(isHidden: isSplitOpen)
                // C82: a tap on the circle opens now playing out of it.
                .environment(nowPlaying)
        }
        // The phone's forced unfold: the mini-player's copy flying into its open place (C32).
        .overlay {
            if !sideInsets.hasRail {
                UnfoldFlightCopy { nowPlaying.open() }
                    .environment(nowPlaying)
            }
        }
    }

    /// Now playing (the cover, or beside the app on the Duo) and the end of the unfold's flight.
    private var withNowPlaying: some View {
        withOverTabs
        // Behind the full-screen player on the inner display (C84) the app slides a little away under it (C90: in
        // `SplitAppWidth`, so a close from full screen brings it back with the split's value rather than at its
        // end), and is out of reach and of VoiceOver's until the player is back in its half.
        .allowsHitTesting(!isFullScreenOpen)
        .accessibilityHidden(isFullScreenOpen)
        // On the Duo's inner display with now playing open, the app keeps the half left of the hinge, with
        // no mini-player (C30 bug 17). It narrows as the player slides in from the trailing edge and widens as
        // it slides out, frame by frame on the split's one value (C83, C89: the spring or the finger), so the
        // pages reflow and the tab bar slides along with them. Settings is laid over that half: the player beside
        // it stays.
        .modifier(SplitAppWidth(
            opening: nowPlaying, isOn: isSplitOpen, narrow: DuoSplit.hinge(in: window) - sideInsets.leading,
            fullScreenShift: isFullScreenOpen ? DuoSplit.hinge(in: window) / 4 : 0,
            strip: hinge != .none ? sideInsets.trailing : 0
        ))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // C100 (the owner, 1.1.1 (4): a black flash at the top right as split view closed): on the Duo, behind the app
        // and the player, the app's own background over the whole window, status bar band and all. The app widens from
        // its safe area's width while the player's edge goes from the window's, so between the two (and anywhere a
        // frame leaves bare) the window's own colour showed (white or black, `systemBackground`); now it's the page's.
        .background {
            if hinge != .none { Palette.background.ignoresSafeArea() }
        }
        // Folded with the player beside the app (C95): until the cover display's page is presented (a few frames),
        // its backdrop stands where the player is, so the slide starts from the half with no gap.
        .overlay {
            if nowPlaying.foldSlide == .outOfSplit {
                FoldSlideStandIn(opening: nowPlaying, coverArt: player.currentSong?.coverArt, client: account.client)
                    .ignoresSafeArea()
            }
        }
        // A full-screen presentation with no animation of its own and a clear background: now playing
        // draws its own open and close inside it, out of the mini-player and back (C26, D104).
        .fullScreenCover(isPresented: Binding(
            get: { nowPlaying.isPresented && !splitsPlayer },
            // Taken down because the Duo unfolded with the player open (C83): the player carries on beside the
            // app, so this isn't a close.
            set: { if !$0, !splitsPlayer { nowPlaying.finishClosing() } }
        )) {
            NowPlayingHost()
                .environment(nowPlaying)
                // A page opened from the player closes it first.
                .environment(\.openLibraryRoute) { route in
                    nowPlaying.close()
                    openInCurrentTab(route)
                }
        }
        // Now playing beside the app, in the half right of the hinge (C30 bug 17).
        .overlay(alignment: .topLeading) {
            if isSplitOpen {
                // The half right of the hinge, or the whole display in full screen (C84).
                let area = fullScreenPlayer.isOn ? CGRect(origin: .zero, size: window) : DuoSplit.playerArea(in: window)
                NowPlayingHost()
                    .environment(nowPlaying)
                    .environment(fullScreenPlayer)
                    .environment(\.nowPlayingLandsUnderPages, !overTabsPath.isEmpty)
                    .environment(\.openLibraryRoute) { route in
                        // From full screen, back to the half first, then the close (C84).
                        fullScreenPlayer.close(reduceMotion: UIAccessibility.isReduceMotionEnabled) { nowPlaying.close() }
                        openInCurrentTab(route)
                    }
                    // Its area and its leading edge, frame by frame as it widens or narrows (C84).
                    .modifier(DuoPlayerReach(start: area.minX, window: window, insetLeading: sideInsets.leading))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The song's cover and backdrop are decoded before now playing opens, so its first frame has them (C15, D76).
        .task(id: player.currentSong?.coverArt) {
            await NowPlayingCovers.warm(coverArt: player.currentSong?.coverArt, client: account.client)
        }
        // Anything that changes the chrome under a flight ends it at once.
        // Beside the player, a page scrolled down shrinks the tab bar a little (C83).
        .onChange(of: narrowsApp, initial: true) { _, narrows in DuoSplitShrink.shared.isEnabled = narrows }
        // The split's chrome (the tab bar's train, the toolbar's flight, the mini-player) follows its progress, which
        // the open's and the close's springs and the drags write (C88). Not when the player was carried across a
        // posture change: that's below.
        // N105: read in a modifier of its own. Read here, every frame of the split drew the whole root again (every tab, and
        // all that is handed to the hosting controllers inside): about 40% of each frame's work.
        .modifier(FollowsSplit(opening: nowPlaying) { progress in
            // (C90: a close of a carried player is a close like any other: without its train the mini-player
            // never came back.)
            // (C95: nor under a fold's or an unfold's slide, which moves the app's half as one piece.)
            guard splitsPlayer, nowPlaying.foldSlide == nil, !nowPlaying.isCarriedAcross || progress < 1 else { return }
            DuoSplitChrome.apply(progress: progress, halfWidth: splitHalfWidth)
        })
        // Closed, the full screen goes with it: the next open is beside the app (C84).
        .onChange(of: nowPlaying.isPresented) { _, isPresented in
            if !isPresented { fullScreenPlayer.reset() }
        }
        // The Duo folded or unfolded (C83): an open player stays open in its new place. C95 (D275 (1)): it slides
        // between the half and the whole display with the app's half (`FoldSlide`, played by now playing), its chrome
        // at rest; only a fold from the inner display's full screen keeps C88's train out to the hinge. With no
        // player, the chrome is put back as it is at rest.
        .onChange(of: splitsPlayer) { _, splits in
            #if DEBUG
            NSLog("DuoState splits=%d presented=%d phase=%@", splits ? 1 : 0, nowPlaying.isPresented ? 1 : 0, String(describing: scenePhase))
            #endif
            // A fold from full screen has no half to widen from (C95).
            let wasFullScreen = fullScreenPlayer.isOn
            fullScreenPlayer.reset()
            nowPlaying.isWidening = false
            if nowPlaying.isPresented {
                // Folded, the page is presented again on the cover display, and unfolded that presentation goes: UIKit
                // slid it up from the foot and away (filmed, before C95 too), under the slide. Both run with no animation.
                DuoSplitChrome.withoutUIKitAnimations(frames: 2)
                let slides = !UIAccessibility.isReduceMotionEnabled && (splits || !wasFullScreen)
                if slides {
                    let way: PlayerOpening.FoldSlideWay = splits ? .intoSplit : .outOfSplit
                    nowPlaying.prepareFoldSlide(way, hinge: DuoSplit.hinge(in: window))
                    // C104: the page's new host plays the slide as it appears. With no new host (a posture that
                    // went and came back within one update, logged on a return to the app), nobody did: the slide
                    // stayed prepared for good, and with it neither the swipe right nor the pull down began. If it
                    // is still waiting a few frames on, it's played from here.
                    Task { @MainActor in
                        await DuoSplitChrome.frames(6)
                        if nowPlaying.foldSlide == way, !nowPlaying.isSplitMoving { nowPlaying.runFoldSlide() }
                    }
                }
                DuoSplitChrome.carried(into: splits, halfWidth: splitHalfWidth, slides: slides)
            } else if !splits {
                DuoSplitChrome.reset()
            }
        }

        .onChange(of: FlightEnds(tab: selection, nowPlaying: nowPlaying.isPresented, overTabs: !overTabsPath.isEmpty, window: window, pages: [homePath.count, newPath.count, libraryPath.count, searchPath.count, hub.path.count])) {
            UnfoldFlight.shared.end()
        }
    }

    /// The sheets and what the pages below find in the environment.
    private var withSheets: some View {
        withNowPlaying
        .songSheets(songSheets)
        .playlistSheets(playlistSheets)
        .environment(\.openLibraryRoute, openInCurrentTab)
        // The import's offer after this account's first sign-in (C75, D254): not while the device's
        // approval or Smart Downloads' question is up. Its page opens over Settings, where it lives.
        .importOfferSheet(
            importOffer,
            account: account.active?.accountKey.login,
            isBlocked: account.approval != nil || smartDownloads.question != nil || account.state != .authenticated
        ) {
            openOverTabs(.settings)
            openOverTabs(.importMusic)
        }
        #if DEBUG
        .task { importOffer.offerIfAsked(account: account.active?.accountKey.login) }
        // `-UITestOpenSettings`: Settings opens by itself (a look at its tabs), a second after the launch, or
        // `-UITestOpenSettingsAfter <seconds>` after it (C103: beside a player already open).
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-UITestOpenSettings") else { return }
            let wait = UserDefaults.standard.double(forKey: "UITestOpenSettingsAfter")
            try? await Task.sleep(for: .seconds(wait > 0 ? wait : 1))
            openOverTabs(.settings)
        }
        #endif
        // The Missing Music list's quiet note, once per sync of the library (C75, D255).
        .task(id: library.lastSynced) {
            guard library.lastSynced != nil, let mark = account.active?.accountKey.mark,
                  let text = await MissingArrivalToast.text(account: mark, songs: library.allSongs, albums: library.allAlbums, artists: library.artists),
                  !Task.isCancelled else { return }
            toasts.show(text)
        }
        .environment(pinnedPlaylists)
        .environment(library)
        .environment(hub)
        .environment(duoChrome)
        // The server's section for missing songs, for the grey rows and the Library's bar (C117, D298).
        .environment(\.serverMissing, serverMissing)
    }

    /// The way into the server's section for missing songs, while the server offers it to this account.
    private var serverMissing: ServerMissingLink? {
        guard hub.offersMissing, let tab = hub.tab else { return nil }
        return ServerMissingLink(tabTitle: tab.title, tabSymbol: HubSymbol.resolve(tab.symbol)) { artist in
            overTabsPath.removeAll()
            selection = .hub
            Task { await hub.openMissing(artist: artist) }
        }
    }

    /// The Duo's side strip, hinge and window, and the fold's state.
    private var withDuoReading: some View {
        withSheets
        // How wide the Duo's side strip is, for the pages below (C17).
        // C104 (D280 (4), (8); logged on the Duo's simulator): once the app is in the background iOS lays the scene out
        // again for its snapshots, at other sizes (the other display's, the display turned: 669 x 951 for a window of
        // 678 x 466) and back. Taken as a fold and an unfold, each pass moved an open player to the other
        // presentation and back (its drags' hand-over lost on the way, so the grabber's swipe right did nothing
        // after a return to the app), and reset the circle. On the Duo what is reported in the background is only
        // kept, and taken when the app is back if it still holds (a Duo folded while the app was away).
        // (What is reported once the app is back is newer than anything kept: the kept one is dropped.)
        .readsSideInsets(Binding(get: { sideInsets }, set: { new in
            if defersGeometry {
                whileAway.sideInsets = new
            } else {
                whileAway.sideInsets = nil
                sideInsets = new
            }
        }))
        .readsHinge(Binding(get: { hinge }, set: { new in
            if defersGeometry {
                whileAway.hinge = new
            } else {
                whileAway.hinge = nil
                hinge = new
            }
        }))
        .onGeometryChange(for: CGSize.self) { proxy in
            let insets = proxy.safeAreaInsets
            return CGSize(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom
            )
        } action: { size in
            #if DEBUG
            NSLog("DuoState window %.0fx%.0f phase=%@ hinge=%@ deferred=%d", size.width, size.height, String(describing: scenePhase), String(describing: hinge), defersGeometry ? 1 : 0)
            #endif
            if defersGeometry {
                whileAway.window = size
            } else {
                whileAway.window = nil
                take(window: size)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase != .background else { return }
            let kept = whileAway
            whileAway = AwayGeometry()
            if let posture = kept.hinge, posture != hinge { withTransaction(\.disablesAnimations, true) { hinge = posture } }
            if let insets = kept.sideInsets, insets != sideInsets { sideInsets = insets }
            if let size = kept.window, size != window { take(window: size) }
        }
        #if DEBUG
        .task { await UITestHooks.openPlayerIfAsked(player: player, nowPlaying: nowPlaying) }
        .task { await UITestHooks.changeHingeIfAsked(nowPlaying: nowPlaying, hinge: $hinge) }
        .task { await UITestHooks.foldIfAsked(player: player, chrome: duoChrome) }
        .task { await DuoSplitChrome.scrollIfAsked() }
        #endif
        .onChange(of: sideInsets.hasRail) {
            #if DEBUG
            NSLog("DuoState hasRail=%d phase=%@", sideInsets.hasRail ? 1 : 0, String(describing: scenePhase))
            #endif
            duoChrome.reset()
        }
    }

    /// The library's sync with the account.
    private var withLibrary: some View {
        withDuoReading
        .task {
            await library.start(
                client: account.client, cacheKey: account.active?.id.uuidString, account: account.active?.accountKey.mark
            ) {
                downloads.offlineSnapshot()
            }
        }
        // Signed out or switched: this account's sync stops with its tabs (C32). (Not when Settings is laid over
        // the tabs: they stay in the window under it, C78.)
        .onDisappear {
            library.stop()
            UnfoldFlight.shared.end()
        }
        // Back online by itself (C10): the lists load again from the server.
        .onChange(of: account.client == nil) {
            if let client = account.client { Task { await library.goOnline(client: client) } }
        }
        // Signed in again to this server with a changed password, or another address in use (C32): the
        // library's next loads use it. Nothing while it has no client: `goOnline` is for that.
        .onChange(of: account.client?.config) { if let client = account.client { library.use(client) } }
        .onChange(of: account.client?.baseURL) { if let client = account.client { library.use(client) } }
    }

    /// The server's tab, asked again when the login, the foreground or the network changes.
    private var withServerTab: some View {
        withLibrary
        // The server's tab: asked at launch and sign-in, whenever the address in use or the account's
        // login changes (back online, LAN or not, Edit Server), on every return to the foreground (D107:
        // how a newly allowed account gets it) and when the network comes back. Another login clears
        // what the old one was shown first.
        .task(id: account.client.map(HubIdentity.init)) {
            hub.use(account: account.client.map(HubIdentity.init)?.account)
            hub.connect = { [account, hubConnector] in
                hubConnector.connection(
                    client: account.client, offline: account.isOffline, profile: account.active?.id
                )
            }
            hub.onToast = { [toasts] in toasts.show($0) }
            // The phone's Missing Music list, for the server's section of it (C117, D298).
            hub.missingList = { [account] in
                account.active.map { MissingMusicModel.store.load(account: $0.accountKey.mark) } ?? MissingList()
            }
            hub.missingAccount = { [account] in account.active?.accountKey.mark }
            await hub.probe()
            await hub.checkMissing()
        }
        .onChange(of: scenePhase) { _, phase in
            #if DEBUG
            NSLog("DuoState phase=%@ window %.0fx%.0f insets=%.0f,%.0f", String(describing: phase), window.width, window.height, sideInsets.leading, sideInsets.trailing)
            #endif
            // (C104: the accent reaches every window again, one made while the app was away too.)
            if phase == .active { appearance.applyToWindows() }
            if phase == .active { Task { await hub.probe(); await hub.checkMissing() } }
            // N84 (D352): has the server's library changed? (At most once a minute; nothing for an empty list.)
            if phase == .active { missingChecker.request(account: account, library: library, stampOnly: true) }
        }
        .onChange(of: network.isConnected) { _, connected in
            if connected { Task { await hub.probe(); await hub.checkMissing() } }
            if connected { missingChecker.request(account: account, library: library, stampOnly: true) }
        }
        // Check Again by itself (N84, D352): once the saved library is there (launch, sign-in, back online)
        // and after each finished library sync.
        .onChange(of: MissingCheckMoment(synced: library.lastSynced, account: account.active?.accountKey.mark, isOnline: account.client != nil), initial: true) {
            missingChecker.request(account: account, library: library)
        }
    }

    /// Pages asked from outside the app, and Home in place of a server's tab that went.
    private var followingLinks: some View {
        withServerTab
        // If the server's tab goes while it's open, Home takes its place.
        // A page asked from Spotlight, Siri, Shortcuts, a quick action or a link (C39).
        .onChange(of: navigator.pending, initial: true) {
            if let destination = navigator.take() { Task { await show(destination) } }
        }
        .onChange(of: hub.isShown) { _, shown in
            if !shown, selection == .hub { selection = .home }
        }
    }

    /// What ends a forced unfold's flight when it changes: the tab, now playing, Settings, the window's size, a page.
    private struct FlightEnds: Equatable {
        var tab: MainTab
        var nowPlaying: Bool
        /// Settings is over the tabs.
        var overTabs: Bool
        var window: CGSize
        /// The tabs' stacks, for a push or a pop.
        var pages: [Int]
    }

    /// What was reported while the app was in the background (C104): the last of each, nil if none.
    private struct AwayGeometry {
        var window: CGSize?
        var sideInsets: SideInsets?
        var hinge: HingePosture?
    }

    /// The Duo in the background: the window's size, its strip and the hinge are iOS's snapshot passes then.
    /// (A phone takes them as they come, as in 1.1.)
    private var defersGeometry: Bool { hinge != .none && scenePhase == .background }

    private func take(window size: CGSize) {
        // On the Duo with no animation: a posture change carries now playing across at once (C83), and the
        // app's width follows the window, not the open's spring. Phones as in 1.1 (C94).
        if hinge != .none {
            withTransaction(\.disablesAnimations, true) { window = size }
        } else {
            window = size
        }
    }

    /// The room the pages' scroll views keep below their content, beyond the system's own (the bottom safe
    /// area); each page takes it with `keepsBottomRoom()`.
    /// The system's bottom inset follows the bar: the open mini-player above it, and 56 pt less with the bar
    /// folded and the mini-player inline. At the bottom of a page the bar is folded; when it unfolds there (a
    /// bounce, the circle) the offset stays, the last row is left under the open mini-player, and the scroll
    /// that would bring it up folds the bar again. So while the bar can fold, the pages keep that difference
    /// as room of their own, and their last row clears the open mini-player too. None on a short screen
    /// (an iPhone in landscape): the mini-player sits inline beside the bar there, and nothing grows.
    private var bottomRoom: CGFloat {
        minimizesOnScroll && showsAccessory && verticalSizeClass != .compact ? Self.foldStep : 0
    }

    /// How much the system's bottom inset shrinks when the bar folds with the mini-player on (measured on the
    /// iPhone 17 Pro, iOS 27.2: 139 pt open, 83 pt folded).
    private static let foldStep: CGFloat = 56

    /// The bar folds on scroll: not on the Duo's cover display, nor before there's a song (above), nor beside the
    /// player on the inner display (C92: the system's minimise ran there under the app's own shrink, D268, and the
    /// phone's nudges rewrote the page's offset under the finger).
    private var minimizesOnScroll: Bool { !sideInsets.hasRail && player.currentSong != nil && !narrowsApp }

    /// The system's accessory, the mini-player, is on.
    private var showsAccessory: Bool {
        // (Left on under Settings, which covers it, C78.)
        // (Nor while the Duo's app widens back from beside the player: it returns with the rail, C83.)
        // (Nor until the tab bar's train is home after that close: then it slides back in, C88.)
        player.currentSong != nil && !isFoldedOnDuo && !narrowsApp
            && !(splitsPlayer && (nowPlaying.isWidening || SplitMiniReturn.shared.keepsAccessoryAway))
    }

    /// The tab bar's width beside the player: the app's half with its leading safe area, which the bar's container
    /// takes in too (measured, C88), so up to the hinge.
    private var splitHalfWidth: CGFloat { DuoSplit.hinge(in: window) }

    /// The system's accessory is off while the Duo's mini-player is folded or melting (the circle, the small
    /// capsule or the copy of the capsule stands in for it).
    private var isFoldedOnDuo: Bool { sideInsets.hasRail && duoChrome.hidesAccessory }

    /// The Duo's inner display, open or half open: now playing opens beside the app (C30 bug 17).
    private var splitsPlayer: Bool { DuoSplit.applies(hinge: hinge, window: window) }

    /// Now playing is open beside the app.
    private var isSplitOpen: Bool { splitsPlayer && nowPlaying.isPresented }

    /// The player is over the whole inner display (C84).
    private var isFullScreenOpen: Bool { isSplitOpen && fullScreenPlayer.isOn }

    /// The app is in the half left of the hinge: from the start of the player's open to the start of its close,
    /// changed inside their animations (C83).
    private var narrowsApp: Bool { isSplitOpen && nowPlaying.isBesideApp }

    /// A page asked from outside the app (C39): over the tab underneath, as a page opened from now playing
    /// is; Search's text in the Search tab. Never on the server's tab: Home takes its place.
    private func show(_ destination: AppDestination) async {
        if nowPlaying.isPresented { nowPlaying.close() }
        overTabsPath.removeAll()
        if selection == .hub { selection = .home }
        switch destination {
        case .search(let text):
            searchPath = []
            selection = .search
            navigator.searchText = text
        case .favorites:
            openInCurrentTab(.favorites)
        case .downloads:
            openInCurrentTab(.downloads)
        case .album(let id):
            // The page loads the album by its ID.
            openInCurrentTab(.album(Album(id: id, name: library.allAlbums.first { $0.id == id }?.name ?? "")))
        case .artist(let id):
            openInCurrentTab(.artist(Artist(id: id, name: library.artists.first { $0.id == id }?.name ?? "")))
        case .playlist(let id):
            // The page's title and its edit actions come from the playlist's name and owner.
            var playlist = library.playlists.first { $0.id == id }
            if playlist == nil { playlist = await SavedLibrary.shared.lists()?.playlists.first { $0.id == id } }
            openInCurrentTab(.playlist(playlist ?? Playlist(id: id, name: "")))
        }
    }

    /// Opens a page in the tab underneath (Flutter pushes it over the current tab), Settings closed first (C78).
    private func openInCurrentTab(_ route: LibraryRoute) {
        overTabsPath.removeAll()
        switch selection {
        case .home: homePath.append(route)
        case .new: newPath.append(route)
        case .hub: hub.path.append(.library(route))
        case .library: libraryPath.append(route)
        case .search: searchPath.append(route)
        }
    }

    /// Opens Settings, or a page that belongs to it, over the tabs; one of the tabs' own pages asked from there
    /// closes them and opens in the tab underneath (C78).
    private func openOverTabs(_ route: LibraryRoute) {
        if let inTab = overTabsPath.open(route) { openInCurrentTab(inTab) }
    }
}

#Preview {
    MainTabView()
        .environment(AccountModel())
        .environment(ToastCenter())
        .environment(PlayerModel())
        .environment(RecommendationModel())
        .environment(DownloadModel())
        .environment(NetworkMonitor())
        .environment(AppNavigator.shared)
        .environment(ImportOffer())
}

/// When Check Again by itself is asked for (N84): the saved library's last sync, the account, online.
private struct MissingCheckMoment: Equatable {
    let synced: Date?
    let account: String?
    let isOnline: Bool
}
