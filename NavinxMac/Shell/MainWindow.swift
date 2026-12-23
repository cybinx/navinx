import AppCore
import ImportKit
import HubKit
import PlaybackKit
import SharedKit
import SubsonicKit
import SwiftUI

/// The signed-in window (M3): Apple Music's layout (a sidebar, a toolbar with back, forward and a search field,
/// the content, a right-hand pane) with the player bar across the bottom while a song is there, as the Flutter
/// desktop layout has it. Made again for every account (`RootView` gives it the account's id), like the iPhone's
/// tabs, so nothing of one account reaches another.
struct MainWindow: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(NetworkMonitor.self) private var network
    @Environment(OpenAccount.self) private var openAccount
    @Environment(AppNavigator.self) private var navigator
    @Environment(LyricsFeed.self) private var lyrics
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(ImportOffer.self) private var importOffer
    @Environment(SmartDownloads.self) private var smartDownloads
    #if DEBUG
    @Environment(\.levelMeter) private var levelMeter
    #endif

    @State private var navigation = WindowNavigation()
    @State private var library = LibraryModel()
    @State private var hub = HubModel()
    @State private var hubConnector = HubConnector()
    @State private var pinnedPlaylists = PinnedPlaylistsModel()
    @State private var songSheets = SongSheets()
    @State private var playlistSheets = PlaylistSheets()
    @State private var searchText = ""
    @State private var searchSubmits = 0
    @FocusState private var searchFocused: Bool
    /// The right-hand pane (Lyrics and Queue) and the full player (M5).
    @State private var panes = PlayerPanes()
    @State private var showsSwitcher = false
    @State private var addingServer = false
    /// Back and Forward put a page's scroll back (M6).
    @State private var scrollMemory = ScrollMemory()
    /// This window's mark in `MainWindowRegistry` (M7).
    @State private var windowID = UUID()
    /// The playing song's blurred cover, for the window's background and the full player's (M12).
    @State private var wash = WashFeed()

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: Binding(get: { navigation.item }, set: { navigation.select($0) }))
                .playerBarRoom(barRoom)
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            // The place's top page: Apple Music switches the content in place (no slide), and the toolbar's back
            // and forward walk `WindowNavigation`'s steps. (SwiftUI's `NavigationStack` here lost pushes on a page
            // with a song list once the song had changed, and emptied a path brought back by Back: M4's log.)
            Group {
                if let route = navigation.path.last {
                    RouteDestination(route: route)
                } else {
                    SidebarPage(item: navigation.item, searchText: $searchText, searchSubmits: searchSubmits)
                }
            }
            .playerBarRoom(barRoom)
            .id(navigation.place)
            .inspector(isPresented: $panes.showsPane) {
                NowPlayingPane()
                    .playerBarRoom(barRoom)
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "What do you want to play?")
        .searchFocused($searchFocused)
        .onSubmit(of: .search) {
            navigation.select(.search)
            searchSubmits += 1
        }
        .onChange(of: searchText) { _, text in
            if !text.isEmpty { navigation.select(.search) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                // On the server's tab, its own screens go first (its path), then the window's steps.
                // Cmd-[ and Cmd-] are the Go menu's (M7).
                Button("Back", systemImage: "chevron.backward") { goBack() }
                    .disabled(!canGoBack)
                Button("Forward", systemImage: "chevron.forward") { navigation.goForward() }
                    .disabled(!navigation.canGoForward)
            }
            ToolbarItem(placement: .primaryAction) {
                ServerButton { showsSwitcher = true }
            }
        }
        // The playing song's cover behind the whole window while the bar shows (M11, D339): the pages, lists and
        // tables leave out their own backgrounds over it.
        .environment(\.windowWashShown, washShown)
        .scrollContentBackground(washShown ? .hidden : .automatic)
        .alternatingRowBackgrounds(washShown ? .disabled : .automatic)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.currentSong != nil {
                PlayerBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Under the full player nobody sees the small level bars: they hold still (M12, D346).
        .environment(\.levelBarsPaused, showsFullPlayer)
        // The background of the window, and of the full player: the blurred cover as the full player's (M12, D343).
        .background { WindowWash(isShown: washShown, feed: wash) }
        // Dark-styled while a song is there, whatever the Mac's appearance: light texts on the cover (D344).
        .windowDarkStyle(washDark)
        // The full player over the whole window, the toolbar hidden under it (M5); Esc closes it. Its background
        // is the window's own, drawn again from the same feed: nothing behind changes as it opens.
        .overlay {
            if showsFullPlayer {
                FullPlayer()
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .environment(wash)
        .toolbar(panes.showsFullPlayer ? .hidden : .automatic, for: .windowToolbar)
        .overlay(alignment: .bottom) {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .frame(maxWidth: 480)
                    .padding(.bottom, player.currentSong == nil || panes.showsFullPlayer ? 24 : PlayerBar.height + 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: toasts.current)
        .animation(.snappy, value: player.currentSong == nil)
        // The menus' way to this window's pages, panes and sheets while it's the key window (M7); Cmd-F is
        // Edit › Find.
        .focusedSceneValue(\.mainWindow, actions)
        // Space plays and pauses (outside text fields) in this window and the mini player (M7).
        .background {
            WindowReader {
                SpaceBarPlayback.shared.take($0)
                scrollMemory.window = $0
            }
        }
        .onAppear {
            MainWindowRegistry.shared.set(actions, owner: windowID)
            navigation.willLeave = { [scrollMemory] in scrollMemory.save(stamp: $0.stamp) }
            navigation.didReturn = { [scrollMemory] in scrollMemory.restore(stamp: $0.stamp) }
        }
        .sheet(isPresented: $showsSwitcher) {
            ServerPickerSheet(onAddServer: { addingServer = true })
        }
        .sheet(isPresented: $addingServer) {
            AddServerView()
        }
        .songSheets(songSheets)
        .playlistSheets(playlistSheets)
        .environment(\.openLibraryRoute) { navigation.open($0) }
        .environment(\.closePage) { navigation.closePage() }
        .environment(\.serverMissing, serverMissing)
        // The Missing Music list's quiet note, once per sync of the library (C75, D255).
        .task(id: library.lastSynced) {
            guard library.lastSynced != nil, let mark = account.active?.accountKey.mark,
                  let text = await MissingArrivalToast.text(account: mark, songs: library.allSongs, albums: library.allAlbums, artists: library.artists),
                  !Task.isCancelled else { return }
            toasts.show(text)
        }
        // A page Settings asked for (the import, Missing Music, Playlist Downloads: M6).
        .onChange(of: openAccount.requestedRoute, initial: true) {
            if let route = openAccount.takeRequestedRoute() { navigation.open(route) }
        }
        // The import's offer after this account's first sign-in (C75, D254): not while the device's approval or
        // Smart Downloads' question is up. Its page opens in this window.
        .importOfferSheet(
            importOffer,
            account: account.active?.accountKey.login,
            isBlocked: account.approval != nil || smartDownloads.question != nil || account.state != .authenticated
        ) {
            navigation.open(.importMusic)
        }
        // A page asked from a link (later Spotlight, Siri and Shortcuts, M7).
        .onChange(of: navigator.pending, initial: true) {
            if let destination = navigator.take() { Task { await show(destination) } }
        }
        .environment(navigation)
        .environment(panes)
        .environment(library)
        .environment(hub)
        .environment(pinnedPlaylists)
        .modifier(LibrarySync(library: library))
        .modifier(MissingCheck(library: library))
        // The Settings window reads this account's server tab and library.
        .onAppear {
            openAccount.hub = hub
            openAccount.library = library
        }
        .onDisappear {
            MainWindowRegistry.shared.clear(owner: windowID)
            if openAccount.hub === hub { openAccount.hub = nil }
            if openAccount.library === library { openAccount.library = nil }
        }
        .modifier(ServerTab(hub: hub, connector: hubConnector, navigation: navigation))
        #if DEBUG
        .task {
            await PageCheck.runIfAsked(.init(
                navigation: navigation, library: library, account: account, player: player, downloads: downloads, searchText: $searchText,
                hubShown: hub.isShown
            ))
        }
        .task {
            await PlayerCheck.runIfAsked(.init(
                panes: panes, player: player, library: library, account: account, downloads: downloads, lyrics: lyrics,
                openWindow: openWindow, mainWindow: { [scrollMemory] in scrollMemory.window }
            ))
        }
        .task {
            SystemCheck.runIfAsked(.init(
                navigation: navigation, library: library, account: account, player: player, panes: panes,
                songSheets: songSheets, playlistSheets: playlistSheets, toasts: toasts, openWindow: openWindow,
                mainWindow: { [scrollMemory] in scrollMemory.window }
            ))
        }
        .task {
            await PartsCheck.runIfAsked(.init(
                navigation: navigation, library: library, account: account, player: player, openAccount: openAccount,
                openWindow: openWindow, openSettings: openSettings, scrollMemory: scrollMemory
            ))
        }
        .task {
            await BottomCheck.runIfAsked(.init(
                navigation: navigation, library: library, account: account, player: player, panes: panes,
                meter: levelMeter, scrollMemory: scrollMemory
            ))
        }
        .task {
            await WashCheck.runIfAsked(.init(
                player: player, account: account, panes: panes, meter: levelMeter, openWindow: openWindow, mainWindow: { [scrollMemory] in scrollMemory.window }
            ))
        }
        .task {
            await WidgetCheck.runIfAsked(account: account, library: library, player: player)
        }
        .task {
            SettingsCheck.runIfAsked(.init(
                navigation: navigation, account: account, openSettings: openSettings,
                mainWindow: { [scrollMemory] in scrollMemory.window }
            ))
        }
        #endif
    }

    /// The window's wash (M11): while a song is there, as the bar.
    private var washShown: Bool { player.currentSong != nil }

    /// The full player is over the window (only with a song).
    private var showsFullPlayer: Bool { panes.showsFullPlayer && player.currentSong != nil }

    private var washDark: Bool {
        #if DEBUG
        if WashCheck.switches.plainStyle { return false }
        #endif
        return washShown
    }

    /// The player bar's room under each column (M10, D336): while the bar is there and the full player isn't over it.
    private var barRoom: CGFloat {
        player.currentSong == nil || panes.showsFullPlayer ? 0 : PlayerBar.height
    }

    /// The way into the server's section for missing songs, while the server offers it to this account (C117).
    private var serverMissing: ServerMissingLink? {
        guard hub.offersMissing, let tab = hub.tab else { return nil }
        return ServerMissingLink(tabTitle: tab.title, tabSymbol: Sidebar.symbol(tab.symbol)) { artist in
            navigation.select(.hub)
            Task { await hub.openMissing(artist: artist) }
        }
    }

    /// A page asked from outside the window (the iPhone's `show`): over the item shown (Home in place of the
    /// server's tab); Search's text in Search.
    private func show(_ destination: AppDestination) async {
        let item = navigation.item == .hub ? SidebarItem.home : navigation.item
        let open: (LibraryRoute) -> Void = { route in
            if item == navigation.item { navigation.open(route) } else { navigation.open(route, on: item) }
        }
        switch destination {
        case .search(let text):
            navigation.select(.search)
            // Search takes it as typed and keeps it as a recent search (the iPhone's).
            navigator.searchText = text
        case .favorites:
            navigation.select(.liked)
        case .downloads:
            navigation.select(.downloaded)
        case .album(let id):
            open(.album(Album(id: id, name: library.allAlbums.first { $0.id == id }?.name ?? "")))
        case .artist(let id):
            open(.artist(Artist(id: id, name: library.artists.first { $0.id == id }?.name ?? "")))
        case .playlist(let id):
            var playlist = library.playlists.first { $0.id == id }
            if playlist == nil { playlist = await SavedLibrary.shared.lists()?.playlists.first { $0.id == id } }
            open(.playlist(playlist ?? Playlist(id: id, name: "")))
        }
    }

    /// The toolbar's and the Go menu's Back: the server's tab's own pushed screen first, then the window's step.
    private func goBack() {
        if popsServerScreen { hub.path.removeLast() } else { navigation.goBack() }
    }

    private var canGoBack: Bool { navigation.canGoBack || popsServerScreen }

    /// What the menus act on (M7): this window's pages, panes and sheets.
    private var actions: MainWindowActions {
        MainWindowActions(
            navigation: navigation, panes: panes, songSheets: songSheets, playlistSheets: playlistSheets,
            library: library, hub: hub, focusSearch: { searchFocused = true }, goBack: goBack,
            canGoBack: { [navigation, hub] in navigation.canGoBack || (navigation.item == .hub && navigation.path.isEmpty && !hub.path.isEmpty) }
        )
    }

    /// Back takes the server's tab's own pushed screen away first.
    private var popsServerScreen: Bool {
        navigation.item == .hub && navigation.path.isEmpty && !hub.path.isEmpty
    }
}

/// The library's sync with the account, as the iPhone's tabs run it.
private struct LibrarySync: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    let library: LibraryModel

    func body(content: Content) -> some View {
        content
            .task {
                await library.start(
                    client: account.client, cacheKey: account.active?.id.uuidString, account: account.active?.accountKey.mark
                ) {
                    downloads.offlineSnapshot()
                }
            }
            .task { await library.loadLibraryIfNeeded() }
            .onDisappear { library.stop() }
            // Back online by itself (C10): the lists load again from the server.
            .onChange(of: account.client == nil) {
                if let client = account.client { Task { await library.goOnline(client: client) } }
            }
            .onChange(of: account.client?.config) { if let client = account.client { library.use(client) } }
            .onChange(of: account.client?.baseURL) { if let client = account.client { library.use(client) } }
    }
}

/// Check Again by itself, for the Missing Music list (N84, D352), asked as the iPhone's `MainTabView` asks: once
/// the saved library is there (launch, sign-in, back online) and after each finished sync, and on a return to
/// the window or the network (then only if the server's library changed). One checker for the whole app, so two
/// windows never run it twice at once.
private struct MissingCheck: ViewModifier {
    @MainActor static let checker = MissingAutoChecker()

    @Environment(AccountModel.self) private var account
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    let library: LibraryModel

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Self.checker.request(account: account, library: library, stampOnly: true) }
            }
            .onChange(of: network.isConnected) { _, connected in
                if connected { Self.checker.request(account: account, library: library, stampOnly: true) }
            }
            .onChange(of: MissingCheckMoment(synced: library.lastSynced, account: account.active?.accountKey.mark, isOnline: account.client != nil), initial: true) {
                Self.checker.request(account: account, library: library)
            }
    }
}

/// When Check Again by itself is asked for (N84): the saved library's last sync, the account, online.
private struct MissingCheckMoment: Equatable {
    let synced: Date?
    let account: String?
    let isOnline: Bool
}

/// The server's tab (C27, D106, D107): asked at sign-in, whenever the login or address changes, on every return
/// to the window and when the network comes back, as on the iPhone.
private struct ServerTab: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.scenePhase) private var scenePhase
    let hub: HubModel
    let connector: HubConnector
    let navigation: WindowNavigation

    func body(content: Content) -> some View {
        content
            .task(id: account.client.map(HubIdentity.init)) {
                hub.use(account: account.client.map(HubIdentity.init)?.account)
                hub.connect = { [account, connector] in
                    connector.connection(client: account.client, offline: account.isOffline, profile: account.active?.id)
                }
                hub.onToast = { [toasts] in toasts.show($0) }
                hub.missingList = { [account] in
                    account.active.map { MissingMusicModel.store.load(account: $0.accountKey.mark) } ?? MissingList()
                }
                hub.missingAccount = { [account] in account.active?.accountKey.mark }
                await hub.probe()
                await hub.checkMissing()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await hub.probe(); await hub.checkMissing() } }
            }
            .onChange(of: network.isConnected) { _, connected in
                if connected { Task { await hub.probe(); await hub.checkMissing() } }
            }
            // If the server's tab goes while it's open, Home takes its place.
            .onChange(of: hub.isShown) { _, shown in
                if !shown, navigation.item == .hub { navigation.select(.home) }
            }
    }
}

/// A page M4 builds: its title, and nothing under it yet.
struct PlaceholderPage: View {
    let title: String

    var body: some View {
        ScrollView {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 16)
        }
        .navigationTitle(title)
        .navigationBarBackButtonHidden(true)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Where Apple Music has the account: the server in use and its state; opens the server switcher.
private struct ServerButton: View {
    @Environment(AccountModel.self) private var account
    let action: () -> Void

    private var color: Color {
        switch account.state {
        case .authenticated: Palette.green
        default: Palette.orange
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(account.active?.shownServerName ?? "")
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .help(account.active.map { "\($0.username) • \($0.displayURL)" } ?? "")
        .accessibilityLabel("Switch Server")
    }
}
