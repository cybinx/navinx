import AppCore
import AppKit
import HubKit
import PlaybackKit
import SharedKit
import SubsonicKit
import SwiftUI

// The menu bar's commands (M7, D326), laid out as Apple Music's on the Mac: File, Edit, Song, View, Go, Controls,
// Window and Help. The player's commands act on the shared `PlayerModel` from any window; the window's (its pages,
// its panes, its sheets) on the main window while it's the key one (`focusedSceneValue`); the Song menu on the
// songs selected in the focused list, or the playing song when no list has the keyboard.

/// What the main window lends the menus while it's the key window.
@MainActor
struct MainWindowActions {
    let navigation: WindowNavigation
    let panes: PlayerPanes
    let songSheets: SongSheets
    let playlistSheets: PlaylistSheets
    let library: LibraryModel
    let hub: HubModel
    let focusSearch: () -> Void
    /// Back, with the server's tab's own pushed screen first (the toolbar's Back).
    let goBack: () -> Void
    let canGoBack: () -> Bool
}

/// The open main window's actions, for the menus while another of the app's windows is the key one (the mini
/// player, Settings, the recap) or the app isn't in front: there's one main window, so its menus still act on it,
/// as Apple Music's Go and View menus act on its main window.
@MainActor @Observable
final class MainWindowRegistry {
    static let shared = MainWindowRegistry()
    private(set) var actions: MainWindowActions?
    private var owner: UUID?

    func set(_ actions: MainWindowActions, owner: UUID) {
        self.actions = actions
        self.owner = owner
    }

    func clear(owner: UUID) {
        guard self.owner == owner else { return }
        actions = nil
        self.owner = nil
    }
}

/// A song list with the keyboard: what it has selected, for the Song menu.
@MainActor
struct SongListFocus {
    /// The selected songs, in the list's order.
    let songs: [Song]
}

extension FocusedValues {
    @Entry var mainWindow: MainWindowActions?
    @Entry var songList: SongListFocus?
}

/// Every menu the app adds or changes.
struct NavinxCommands: Commands {
    let models: AppModels

    var body: some Commands {
        // File: New Playlist and Import Music… (one main window: no New Window).
        CommandGroup(replacing: .newItem) {
            FileItems()
        }
        // Edit: Find (the toolbar's search field). Delete and Select All are the system's, acting on the
        // focused list (`onDeleteCommand`, the table's own select all).
        CommandGroup(after: .pasteboard) {
            FindItem()
        }
        CommandMenu("Song") {
            SongItems(player: models.player, account: models.account, downloads: models.downloads, toasts: models.toasts)
        }
        // View: the sidebar (the system's Show/Hide Sidebar), then the player's panes and the page's sort.
        SidebarCommands()
        CommandGroup(after: .sidebar) {
            ViewItems(player: models.player)
        }
        CommandMenu("Go") {
            GoItems()
        }
        CommandMenu("Controls") {
            ControlsItems(player: models.player)
        }
        CommandGroup(replacing: .help) {
            HelpItems()
        }
    }
}

// MARK: File

private struct FileItems: View {
    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Hands the app the way to open the main window (the Dock, links, the menu bar item).
        let _ = MainWindowOpener.shared.use(openWindow)
        Button("New Playlist") { window?.playlistSheets.isCreating = true }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(window == nil)
        Divider()
        Button("Import Music…") { window?.navigation.open(.importMusic) }
            .disabled(window == nil)
    }
}

// MARK: Edit

private struct FindItem: View {
    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }

    var body: some View {
        Divider()
        Button("Find") { window?.focusSearch() }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(window == nil)
    }
}

// MARK: Song

/// The song menu (the right-click menu's items) for the selected songs or, with no list focused, the playing one.
/// Several selected: Play Next, Add to Queue, Add to Playlist and Download take them all; the rest want one.
private struct SongItems: View {
    let player: PlayerModel
    let account: AccountModel
    let downloads: DownloadModel
    let toasts: ToastCenter

    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }
    @FocusedValue(\.songList) private var list

    private var songs: [Song] {
        if let list, !list.songs.isEmpty { return list.songs.map { player.latest($0) } }
        return player.currentSong.map { [player.latest($0)] } ?? []
    }

    var body: some View {
        let songs = songs
        let one = songs.count == 1 ? songs.first : nil
        Button(one?.starred == true ? "Remove from Liked Songs" : "Add to Liked Songs") {
            if let one { SongCommandActions.toggleLiked(one, player: player, toasts: toasts) }
        }
        .disabled(one == nil)
        Divider()
        Button("Play Next") { player.queueUpNext(songs) }
            .disabled(songs.isEmpty)
        Button("Add to Queue") { player.queueUpAll(songs) }
            .disabled(songs.isEmpty)
        Button("Add to Playlist…") {
            if let window { SongCommandActions.addToPlaylist(songs, sheets: window.songSheets) }
        }
        .disabled(songs.isEmpty || window == nil || account.isOffline)
        Divider()
        Button("Go to Album") {
            if let one, let albumID = one.albumID {
                window?.navigation.open(.album(Album(id: albumID, name: one.album ?? "")))
            }
        }
        .disabled(one?.albumID == nil || window == nil)
        Button("Go to Artist") {
            if let one, let artist = one.displayArtists.first, let window {
                ArtistOpening.open(artist, client: account.client, toasts: toasts) { window.navigation.open($0) }
            }
        }
        .disabled(one?.displayArtists.isEmpty != false || window == nil)
        Divider()
        Button(SongCommandActions.downloadTitle(songs, downloads: downloads)) {
            for song in songs where !downloads.isDownloaded(song.id) && !downloads.isSongDownloading(song.id) {
                downloads.downloadSong(song)
            }
        }
        .disabled(account.isOffline || !songs.contains { !downloads.isDownloaded($0.id) && !downloads.isSongDownloading($0.id) })
        Divider()
        Button("Song Info") { if let one { window?.songSheets.infoSong = one } }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(one == nil || window == nil)
    }
}

/// What the Song menu does beyond calling the player.
@MainActor
enum SongCommandActions {
    static func toggleLiked(_ song: Song, player: PlayerModel, toasts: ToastCenter) {
        Task {
            do {
                try await player.toggleFavorite(for: song)
                toasts.show(song.starred ? "Removed from Liked Songs" : "Added to Liked Songs")
            } catch {
                toasts.show("Error: \(error.localizedDescription)")
            }
        }
    }

    /// One song: the song menu's chooser and its duplicate question; several: added at once, skipping the ones
    /// the playlist has (Add all's rule, D166).
    static func addToPlaylist(_ songs: [Song], sheets: SongSheets) {
        if songs.count == 1, let song = songs.first {
            sheets.playlistRequest = PlaylistRequest(song: song, title: "Add to Playlist")
        } else if !songs.isEmpty {
            sheets.songsRequest = SongsRequest(songs: songs)
        }
    }

    static func downloadTitle(_ songs: [Song], downloads: DownloadModel) -> String {
        if songs.count == 1, let song = songs.first {
            if downloads.isDownloaded(song.id) { return "Downloaded" }
            if downloads.isSongDownloading(song.id) { return "Downloading..." }
        }
        return "Download"
    }
}

extension PlayerModel {
    /// Several songs to play next: at the top of the user's queue, in their order (N88, D364).
    func queueUpNext(_ songs: [Song]) {
        queueUpNextAll(songs)
    }
}

// MARK: View

private struct ViewItems: View {
    let player: PlayerModel

    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }

    var body: some View {
        Divider()
        let panes = window?.panes
        Button(panes?.isShowing(.lyrics) == true ? "Hide Lyrics" : "Show Lyrics") {
            withAnimation(.snappy) { panes?.toggle(.lyrics) }
        }
        .keyboardShortcut("l", modifiers: [.command, .option])
        .disabled(panes == nil)
        Button(panes?.isShowing(.queue) == true ? "Hide Playing Next" : "Show Playing Next") {
            withAnimation(.snappy) { panes?.toggle(.queue) }
        }
        .keyboardShortcut("u", modifiers: [.command, .option])
        .disabled(panes == nil)
        Button(panes?.showsFullPlayer == true ? "Close Full Player" : "Full Player") {
            withAnimation(.snappy) { panes?.showsFullPlayer.toggle() }
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .disabled(panes == nil || player.currentSong == nil)
        SortItems(item: window?.navigation.item)
        Divider()
    }
}

/// View › Sort By, on the pages whose sort is a setting (Albums and Artists).
private struct SortItems: View {
    let item: SidebarItem?

    @AppStorage(LibrarySortKeys.albums) private var albumSort = "name"
    @AppStorage(LibrarySortKeys.artists) private var artistSort = "name"

    var body: some View {
        switch item {
        case .albums?:
            Divider()
            Picker("Sort By", selection: $albumSort) {
                ForEach(LibraryBrowse.AlbumSort.allCases, id: \.self) { Text($0.title).tag("\($0)") }
            }
        case .artists?:
            Divider()
            Picker("Sort By", selection: $artistSort) {
                ForEach(LibraryBrowse.ArtistSort.allCases, id: \.self) { Text($0.title).tag("\($0)") }
            }
        default:
            EmptyView()
        }
    }
}

/// The Albums and Artists pages' sort settings (M4), shared with View › Sort By.
enum LibrarySortKeys {
    static let albums = "macAlbumsSort"
    static let artists = "macArtistsSort"
}

// MARK: Go

private struct GoItems: View {
    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }

    var body: some View {
        Button("Back") { window?.goBack() }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(window?.canGoBack() != true)
        Button("Forward") { window?.navigation.goForward() }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(window?.navigation.canGoForward != true)
        Divider()
        item("Home", .home)
        item("New", .new)
        if let tab = window?.hub.tab {
            item(tab.title, .hub)
        }
        item("Search", .search)
        Divider()
        item("Albums", .albums)
        item("Artists", .artists)
        item("Songs", .songs)
        item("Liked Songs", .liked)
        item("Downloaded Songs", .downloaded)
        item("All Playlists", .allPlaylists)
    }

    private func item(_ title: String, _ item: SidebarItem) -> some View {
        Button(title) { window?.navigation.select(item) }
            .disabled(window == nil)
    }
}

// MARK: Controls

private struct ControlsItems: View {
    let player: PlayerModel

    @FocusedValue(\.mainWindow) private var focusedWindow
    private var window: MainWindowActions? { focusedWindow ?? MainWindowRegistry.shared.actions }

    var body: some View {
        let hasSong = player.currentSong != nil
        // Space plays and pauses in the main window and the mini player (`SpaceBarPlayback`), never while a
        // text field has the keyboard; the menu item carries no key of its own (D326).
        Button(player.isPlaying ? "Pause" : "Play") { player.playOrPause() }
            .disabled(!hasSong)
        Button("Next") { player.skipNext() }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled(!hasSong)
        Button("Previous") { player.skipPrevious() }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled(!hasSong)
        Divider()
        Button("Go to Current Song") {
            if let song = player.currentSong, let albumID = song.albumID {
                window?.navigation.open(.album(Album(id: albumID, name: song.album ?? "")))
            }
        }
        .keyboardShortcut("l", modifiers: .command)
        .disabled(player.currentSong?.albumID == nil || window == nil)
        Divider()
        Button("Increase Volume") { player.setVolume(min(player.volume + PlayerCommandSteps.volume, 1)) }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(player.volume >= 1)
        Button("Decrease Volume") { player.setVolume(max(player.volume - PlayerCommandSteps.volume, 0)) }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(player.volume <= 0)
        Divider()
        Toggle("Shuffle", isOn: Binding(get: { player.isShuffled }, set: { player.toggleShuffle(forceValue: $0) }))
        Picker("Repeat", selection: Binding(get: { player.repeatMode }, set: { player.changeRepeat($0) })) {
            Text("Off").tag(RepeatMode.off)
            Text("All").tag(RepeatMode.all)
            Text("One").tag(RepeatMode.one)
        }
        Picker("Sleep Timer", selection: Binding(get: { player.sleepTimerChoice }, set: { player.armSleepTimer($0) })) {
            Text("Off").tag(SleepTimerChoice.off)
            ForEach([5, 10, 15, 30], id: \.self) { minutes in
                Text("\(minutes) min").tag(SleepTimerChoice.minutes(minutes))
            }
            Text("End of Song").tag(SleepTimerChoice.whenSongEnds)
        }
    }
}

enum PlayerCommandSteps {
    /// One press of Cmd-Up or Cmd-Down.
    static let volume = 0.1
}

// MARK: Window
// SwiftUI lists the `Window` scenes (Navinx ⌘0, Mini Player ⌥⌘M, Navinx Playback) in the Window menu itself;
// their shortcuts are the scenes' (`NavinxMacApp`).

// MARK: Help

private struct HelpItems: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Navinx Support") { openURL(PublicPages.support) }
        Button("Privacy Policy") { openURL(PublicPages.privacyPolicy) }
    }
}

// MARK: Opening the main window from anywhere

/// Opens or brings forward the main window from places with no window of their own: the Dock, a link or a page
/// asked by Spotlight or Shortcuts while it's closed, the menu bar item. SwiftUI's `openWindow` is lent by the
/// menu bar's File menu, which is always there.
@MainActor
final class MainWindowOpener {
    static let shared = MainWindowOpener()
    private var openWindow: OpenWindowAction?
    private var watching = false

    func use(_ action: OpenWindowAction) {
        openWindow = action
    }

    func open() {
        NSApp.activate()
        openWindow?(id: MainWindowScene.id)
    }

    /// Whether the main window is on screen.
    var isMainWindowShown: Bool {
        NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(MainWindowScene.id) == true && $0.isVisible }
    }

    /// A page asked from outside (a link, Spotlight, Shortcuts, the Dock's items) while the main window is closed
    /// opens it; the window then takes the page from `AppNavigator`.
    func watch(_ navigator: AppNavigator) {
        guard !watching else { return }
        watching = true
        follow(navigator)
    }

    private func follow(_ navigator: AppNavigator) {
        withObservationTracking {
            _ = navigator.pending
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if navigator.pending != nil, !self.isMainWindowShown { self.open() }
                self.follow(navigator)
            }
        }
    }
}
