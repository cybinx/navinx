/// A line for `-SystemCheck` from code outside the check (nothing in a release build).
func systemNote(_ text: @autoclosure () -> String) {
    #if DEBUG
    SystemCheck.note(text())
    #endif
}

#if DEBUG
import AppCore
import AppIntents
import AppKit
import CoreSpotlight
@preconcurrency import MediaPlayer
import PlaybackKit
import SubsonicKit
import SwiftUI

/// M7's one check of the Mac's system features (debug builds only, with `-SystemCheck`): the menus (their
/// items and shortcuts, enabled against the window and a focused list, and firing the right functions), Space in
/// the main window, the mini player and not in a text field, the remote commands and Now Playing, the Dock's
/// menu and its reopen, the menu bar item shown and hidden, drops onto a throwaway playlist of `api`'s (deleted
/// after) and into the queue (put back), a link, and Spotlight's index. Counts, states and the app's own menu
/// titles only; never a song's name, an address or a key. Sound is muted for the run and put back.
@MainActor
enum SystemCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-SystemCheck") }

    static func note(_ line: String) {
        guard isAsked else { return }
        print("SystemCheck \(line)")
        fflush(stdout)
    }

    struct Window {
        let navigation: WindowNavigation
        let library: LibraryModel
        let account: AccountModel
        let player: PlayerModel
        let panes: PlayerPanes
        let songSheets: SongSheets
        let playlistSheets: PlaylistSheets
        let toasts: ToastCenter
        let openWindow: OpenWindowAction
        let mainWindow: () -> NSWindow?
    }

    private static var hasRun = false

    static func runIfAsked(_ window: Window) {
        guard isAsked, !hasRun else { return }
        hasRun = true
        // Unstructured: the window's task stops when the check closes the window.
        Task { await run(window) }
    }

    private static func run(_ window: Window) async {
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        try? await Task.sleep(for: .seconds(2))
        await window.library.loadLibraryIfNeeded()
        let player = window.player
        let volume = player.volume
        player.setVolume(0)
        // Launched from a terminal, the app isn't the active one: no key window, so no focused scene for the
        // menus. The check brings it forward.
        NSApp.activate(ignoringOtherApps: true)
        window.mainWindow()?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(1))
        note("app active \(NSApp.isActive), main window key \(window.mainWindow()?.isKeyWindow == true)")
        if player.currentSong == nil, !window.library.allSongs.isEmpty {
            player.playInOrder(Array(window.library.allSongs.prefix(5)))
            try? await Task.sleep(for: .seconds(3))
            player.pause()
        }
        note("song loaded \(player.currentSong != nil), queue \(player.queue.count)")
        listMenus()
        await menus(window)
        await space(window)
        nowPlaying(player)
        dock(player)
        await menuBarItem()
        await drops(window)
        await link(window)
        await spotlight(window)
        await reopen(window)
        player.setVolume(volume)
        note("done")
    }

    // MARK: The menus

    private static func listMenus() {
        guard let main = NSApp.mainMenu else { return }
        for top in main.items.dropFirst() {
            guard let menu = top.submenu else { continue }
            refresh(menu)
            let items = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { item in
                let key = keyText(item)
                let sub = item.submenu.map { " [\($0.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: ", "))]" } ?? ""
                return item.title + (key.isEmpty ? "" : " \(key)") + sub
            }
            note("menu \(top.title): \(items.joined(separator: " | "))")
        }
    }

    private static func keyText(_ item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        var text = ""
        let flags = item.keyEquivalentModifierMask
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let key: String = switch item.keyEquivalent {
        case "\u{F700}": "↑"
        case "\u{F701}": "↓"
        case "\u{F702}": "←"
        case "\u{F703}": "→"
        case " ": "Space"
        case "\u{8}", "\u{7F}": "⌫"
        default: item.keyEquivalent.uppercased()
        }
        return text + key
    }

    private static func refresh(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
    }

    private static func item(_ menu: String, _ title: String) -> (NSMenu, Int)? {
        guard let top = NSApp.mainMenu?.items.first(where: { $0.title == menu })?.submenu else { return nil }
        refresh(top)
        guard let index = top.items.firstIndex(where: { $0.title == title }) else { return nil }
        return (top, index)
    }

    private static func enabled(_ menu: String, _ title: String) -> String {
        guard let (top, index) = item(menu, title) else { return "missing" }
        return top.items[index].isEnabled ? "on" : "off"
    }

    @discardableResult
    private static func fire(_ menu: String, _ title: String) -> Bool {
        guard let (top, index) = item(menu, title), top.items[index].isEnabled else { return false }
        top.performActionForItem(at: index)
        return true
    }

    private static func menus(_ window: Window) async {
        let player = window.player
        // No list has the keyboard: the Song menu is the playing song's.
        window.mainWindow()?.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(500))
        note("no list focused: Song Info \(enabled("Song", "Song Info")), Play Next \(enabled("Song", "Play Next")), Edit Delete \(enabled("Edit", "Delete"))")

        // A focused list: an album's page with two rows selected.
        guard let album = window.library.allAlbums.first(where: { ($0.songCount ?? 0) >= 3 }) else { note("no album"); return }
        window.navigation.open(.album(album))
        try? await Task.sleep(for: .seconds(3))
        guard let table = largestTable(in: window.mainWindow()?.contentView) else { note("no table on the album page"); return }
        window.mainWindow()?.makeFirstResponder(table)
        let firstSong = (0..<table.numberOfRows).first { row in table.rect(ofRow: row).height > 20 && table.view(atColumn: 0, row: row, makeIfNecessary: false) != nil && row > 1 } ?? 2
        table.selectRowIndexes(IndexSet([firstSong, firstSong + 1]), byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(800))
        note("album list focused, 2 rows: Song Info \(enabled("Song", "Song Info")), Play Next \(enabled("Song", "Play Next")), Add to Playlist… \(enabled("Song", "Add to Playlist…")), Edit Delete \(enabled("Edit", "Delete")), Select All \(enabled("Edit", "Select All"))")
        let before = player.queue.count
        let current = player.currentIndex
        fire("Song", "Play Next")
        try? await Task.sleep(for: .milliseconds(500))
        let added = player.queue.count - before
        note("Song › Play Next: queue +\(added), placed after the current song \(added == 2)")
        if added > 0 { player.dropFromQueue(at: IndexSet((current + 1)...(current + added))) }
        fire("Edit", "Select All")
        try? await Task.sleep(for: .milliseconds(500))
        note("Edit › Select All: \(table.selectedRowIndexes.count) of \(table.numberOfRows) rows selected")
        table.selectRowIndexes(IndexSet(integer: firstSong), byExtendingSelection: false)
        try? await Task.sleep(for: .milliseconds(500))
        if fire("Song", "Song Info") {
            try? await Task.sleep(for: .milliseconds(500))
            note("Song › Song Info (one row): sheet \(window.songSheets.infoSong != nil)")
            window.songSheets.infoSong = nil
        } else {
            note("Song › Song Info (one row): off")
        }
        // Liked Songs' list takes Delete (it asks first).
        window.navigation.select(.liked)
        try? await Task.sleep(for: .seconds(3))
        if let liked = largestTable(in: window.mainWindow()?.contentView), liked.numberOfRows > 2 {
            window.mainWindow()?.makeFirstResponder(liked)
            liked.selectRowIndexes(IndexSet(integer: liked.numberOfRows - 1), byExtendingSelection: false)
            try? await Task.sleep(for: .milliseconds(500))
            note("Liked Songs focused: Edit Delete \(enabled("Edit", "Delete"))")
        }
        window.mainWindow()?.makeFirstResponder(nil)

        // File, View, Go and Controls.
        fire("File", "New Playlist")
        try? await Task.sleep(for: .milliseconds(300))
        note("File › New Playlist: asks for a name \(window.playlistSheets.isCreating)")
        window.playlistSheets.isCreating = false
        try? await Task.sleep(for: .milliseconds(300))
        fire("File", "Import Music…")
        try? await Task.sleep(for: .milliseconds(500))
        note("File › Import Music…: page \(window.navigation.path.last == .importMusic)")
        fire("Go", "Albums")
        try? await Task.sleep(for: .milliseconds(500))
        note("Go › Albums: \(window.navigation.item == .albums); Back \(enabled("Go", "Back")), Forward \(enabled("Go", "Forward"))")
        fire("Go", "Back")
        try? await Task.sleep(for: .milliseconds(500))
        note("Go › Back: import page again \(window.navigation.path.last == .importMusic); Forward \(enabled("Go", "Forward"))")
        fire("Go", "Albums")
        try? await Task.sleep(for: .milliseconds(500))
        note("View on Albums: Sort By \(item("View", "Sort By") != nil)")
        fire("View", "Show Lyrics")
        try? await Task.sleep(for: .milliseconds(300))
        let lyricsShown = window.panes.isShowing(.lyrics)
        fire("View", "Hide Lyrics")
        try? await Task.sleep(for: .milliseconds(300))
        note("View › Show Lyrics: pane \(lyricsShown), then Hide Lyrics: closed \(!window.panes.showsPane)")
        fire("View", "Show Playing Next")
        try? await Task.sleep(for: .milliseconds(300))
        note("View › Show Playing Next: queue face \(window.panes.isShowing(.queue))")
        fire("View", "Hide Playing Next")
        fire("View", "Full Player")
        try? await Task.sleep(for: .milliseconds(300))
        note("View › Full Player: \(window.panes.showsFullPlayer)")
        fire("View", "Close Full Player")
        try? await Task.sleep(for: .milliseconds(300))

        let index = player.currentIndex
        fire("Controls", "Next")
        try? await Task.sleep(for: .milliseconds(800))
        let afterNext = player.currentIndex
        fire("Controls", "Previous")
        try? await Task.sleep(for: .milliseconds(800))
        player.pause()
        note("Controls › Next: index \(index)→\(afterNext); Previous: →\(player.currentIndex)")
        player.setVolume(0.5)
        fire("Controls", "Increase Volume")
        let up = player.volume
        fire("Controls", "Decrease Volume")
        fire("Controls", "Decrease Volume")
        note("Controls › volume from 50%: up \(Int((up * 100).rounded()))%, down twice \(Int((player.volume * 100).rounded()))%")
        player.setVolume(0)
        let shuffled = player.isShuffled
        fire("Controls", "Shuffle")
        let toggled = player.isShuffled
        player.toggleShuffle(forceValue: shuffled)
        note("Controls › Shuffle: \(shuffled)→\(toggled), put back")
        let repeatMode = player.repeatMode
        if let (top, index) = item("Controls", "Repeat"), let modes = top.items[index].submenu,
           let one = modes.items.firstIndex(where: { $0.title == "One" }) {
            modes.performActionForItem(at: one)
            note("Controls › Repeat › One: \(player.repeatMode == .one)")
        }
        player.changeRepeat(repeatMode)
        if let (top, index) = item("Controls", "Sleep Timer"), let choices = top.items[index].submenu,
           let five = choices.items.firstIndex(where: { $0.title == "5 min" }) {
            choices.performActionForItem(at: five)
            note("Controls › Sleep Timer › 5 min: armed \(player.sleepTimerDeadline != nil)")
        }
        player.armSleepTimer(.off)
        fire("Controls", "Go to Current Song")
        try? await Task.sleep(for: .milliseconds(500))
        if case .album(let shown)? = window.navigation.path.last {
            note("Controls › Go to Current Song: its album \(shown.id == player.currentSong?.albumID)")
        } else {
            note("Controls › Go to Current Song: no album page")
        }
        fire("Edit", "Find")
        try? await Task.sleep(for: .milliseconds(500))
        note("Edit › Find: a text field has the keyboard \(window.mainWindow()?.firstResponder is NSText)")
        fire("Window", "Navinx Playback")
        try? await Task.sleep(for: .seconds(1))
        let recap = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(RecapWindow.id) == true && $0.isVisible }
        note("Window › Navinx Playback: window \(recap != nil)")
        recap?.close()
    }

    /// The page's list: the largest table in the split view's content column (the sidebar is the first column).
    private static func largestTable(in view: NSView?) -> NSTableView? {
        guard let view else { return nil }
        func firstSplit(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for sub in view.subviews { if let found = firstSplit(sub) { return found } }
            return nil
        }
        guard let split = firstSplit(view), split.arrangedSubviews.count > 1 else { return nil }
        var found: [NSTableView] = []
        func walk(_ view: NSView) {
            if let table = view as? NSTableView { found.append(table) }
            view.subviews.forEach(walk)
        }
        split.arrangedSubviews.dropFirst().forEach(walk)
        return found.max { $0.numberOfRows < $1.numberOfRows }
    }

    // MARK: Space

    private static func postSpace(to window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: 49
            ) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }

    private static func space(_ window: Window) async {
        let player = window.player
        guard let main = window.mainWindow() else { return }
        // The toolbar's search field has the keyboard (Edit › Find puts it there in a key window; this session
        // has none, so the check gives it the keyboard itself): Space is typed, not played.
        main.makeKeyAndOrderFront(nil)
        if !(main.firstResponder is NSText), let frame = main.contentView?.superview {
            func find(_ view: NSView) -> NSSearchField? {
                if let field = view as? NSSearchField { return field }
                for sub in view.subviews { if let found = find(sub) { return found } }
                return nil
            }
            let field = find(frame)
            note("search field found \(field != nil), made first responder \(field.map { main.makeFirstResponder($0) } ?? false)")
        }
        try? await Task.sleep(for: .milliseconds(300))
        note("search field has the keyboard \(main.firstResponder is NSText)")
        var was = player.isPlaying
        postSpace(to: main)
        try? await Task.sleep(for: .seconds(1))
        note("Space in the search field: playing \(was)→\(player.isPlaying) (unchanged \(was == player.isPlaying))")
        main.makeFirstResponder(nil)
        try? await Task.sleep(for: .milliseconds(300))
        was = player.isPlaying
        postSpace(to: main)
        try? await Task.sleep(for: .seconds(1))
        note("Space in the main window: playing \(was)→\(player.isPlaying)")
        if player.isPlaying { player.pause() }
        window.openWindow(id: MiniPlayerWindow.id)
        try? await Task.sleep(for: .seconds(1))
        guard let mini = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(MiniPlayerWindow.id) == true && $0.isVisible }) else {
            note("mini player didn't open")
            return
        }
        mini.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        was = player.isPlaying
        postSpace(to: mini)
        try? await Task.sleep(for: .seconds(1))
        note("Space in the mini player: playing \(was)→\(player.isPlaying)")
        if player.isPlaying { player.pause() }
        mini.close()
        main.makeKeyAndOrderFront(nil)
    }

    // MARK: Now Playing and the remote commands

    private static func nowPlaying(_ player: PlayerModel) {
        let center = MPRemoteCommandCenter.shared()
        let commands: [(String, MPRemoteCommand)] = [
            ("play", center.playCommand), ("pause", center.pauseCommand), ("toggle", center.togglePlayPauseCommand),
            ("next", center.nextTrackCommand), ("previous", center.previousTrackCommand),
            ("seek", center.changePlaybackPositionCommand), ("repeat", center.changeRepeatModeCommand),
            ("shuffle", center.changeShuffleModeCommand), ("skip+", center.skipForwardCommand), ("like", center.likeCommand),
        ]
        note("remote commands: " + commands.map { "\($0.0) \($0.1.isEnabled ? "on" : "off")" }.joined(separator: ", "))
        let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        let keys: [(String, String)] = [
            ("title", MPMediaItemPropertyTitle), ("artist", MPMediaItemPropertyArtist), ("album", MPMediaItemPropertyAlbumTitle),
            ("duration", MPMediaItemPropertyPlaybackDuration), ("elapsed", MPNowPlayingInfoPropertyElapsedPlaybackTime),
            ("artwork", MPMediaItemPropertyArtwork),
        ]
        let state = MPNowPlayingInfoCenter.default().playbackState
        note("now playing info: " + keys.map { "\($0.0) \(info[$0.1] != nil)" }.joined(separator: ", ") + "; state \(state.rawValue) (1 playing, 2 paused)")
    }

    // MARK: The Dock

    private static func dock(_ player: PlayerModel) {
        let menu = NSApp.delegate?.applicationDockMenu?(NSApp)
        let titles = (menu?.items ?? []).map { item -> String in
            if item.isSeparatorItem { return "—" }
            return item.isEnabled || item.submenu != nil ? item.title + (item.state == .on ? " ✓" : "") : "<song line>"
        }
        note("dock menu (\(titles.count) items): \(titles.joined(separator: " | "))")
        if let menu, let shuffle = menu.items.firstIndex(where: { $0.title == "Shuffle" }) {
            let was = player.isShuffled
            menu.performActionForItem(at: shuffle)
            note("dock › Shuffle: \(was)→\(player.isShuffled)")
            player.toggleShuffle(forceValue: was)
        }
    }

    // MARK: The menu bar item

    private static func statusItems() -> String {
        let saved = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("NSStatusItem") }
            .map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        return "[\(saved)] " + NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBar") }
            .map { "visible \($0.isVisible) alpha \($0.alphaValue) width \(Int($0.frame.width)) on screen \($0.occlusionState.contains(.visible))" }
            .joined(separator: "; ")
    }

    private static func menuBarItem() async {
        let shown = statusItems()
        UserDefaults.standard.set(false, forKey: MenuBarPlayer.shownKey)
        try? await Task.sleep(for: .seconds(3))
        let hidden = statusItems()
        UserDefaults.standard.set(true, forKey: MenuBarPlayer.shownKey)
        try? await Task.sleep(for: .seconds(1))
        note("menu bar item: status windows shown \(shown), hidden \(hidden), shown again \(statusItems())")
    }

    // MARK: Drops

    private static func drops(_ window: Window) async {
        let library = window.library
        guard let client = window.account.client else { note("drops: offline"); return }
        let name = "Navinx M7 check \(Int(Date().timeIntervalSince1970))"
        // Any left by an earlier, killed run.
        for old in library.playlists where old.name.hasPrefix("Navinx M7 check") {
            try? await client.deletePlaylist(id: old.id)
        }
        do {
            try await library.createPlaylist(name: name)
        } catch {
            note("drops: playlist create failed")
            return
        }
        guard let made = library.playlists.first(where: { $0.name == name }) else { note("drops: playlist not listed"); return }
        let songs = Array(library.allSongs.prefix(2))
        // The drag's token round trip.
        let drag = DragBoard.drag(.songs(songs))
        let data = (try? JSONEncoder().encode(drag)) ?? Data()
        let back = (try? JSONDecoder().decode(NavinxDrag.self, from: data)).map { DragBoard.items(for: [$0]) } ?? []
        note("drag token: decoded \(back.count) item")
        await SongDrops.drop(back, onto: made, sheets: window.songSheets, account: window.account, library: library, toasts: window.toasts)
        var inside = (try? await client.playlist(id: made.id).songs) ?? []
        note("drop 2 songs on a playlist: it has \(inside.count), the same ones \(inside.map(\.id) == songs.map(\.id)); toast \(window.toasts.current != nil)")
        await SongDrops.drop([.songs(songs)], onto: made, sheets: window.songSheets, account: window.account, library: library, toasts: window.toasts)
        inside = (try? await client.playlist(id: made.id).songs) ?? []
        note("the same 2 again: it has \(inside.count) (skipped)")
        if let album = library.allAlbums.first(where: { ($0.songCount ?? 0) > 0 && ($0.songCount ?? 0) < 20 }) {
            let albumSongs = (try? await client.album(id: album.id).songs) ?? []
            await SongDrops.drop([.album(album)], onto: made, sheets: window.songSheets, account: window.account, library: library, toasts: window.toasts)
            let now = (try? await client.playlist(id: made.id).songs) ?? []
            let expected = inside.count + PlaylistMembership.missing(albumSongs, from: inside).count
            note("drop an album (\(albumSongs.count) songs): it has \(now.count), expected \(expected)")
        }
        // A single song: the song menu's duplicate question.
        await SongDrops.drop([.songs([songs[0]])], onto: made, sheets: window.songSheets, account: window.account, library: library, toasts: window.toasts)
        try? await Task.sleep(for: .seconds(2))
        note("drop one song already there: asks first \(window.songSheets.hasDuplicateQuestion)")
        window.songSheets.dismissDuplicateQuestion()
        do {
            try await client.deletePlaylist(id: made.id)
            await library.refreshPlaylists()
            note("drops: throwaway playlist deleted \(!library.playlists.contains { $0.id == made.id })")
        } catch {
            note("drops: delete failed")
        }
        // Into the queue: between rows, and onto the bar (Play Next); taken out again.
        let player = window.player
        let count = player.queue.count
        let current = player.currentIndex
        await SongDrops.insert([.songs(songs)], at: current + 2, player: player, account: window.account, toasts: window.toasts)
        let placed = player.queue.count > current + 3 && player.queue[current + 2].id == songs[0].id && player.queue[current + 3].id == songs[1].id
        note("drop 2 songs between the queue's rows: +\(player.queue.count - count), in place \(placed), current kept \(player.currentIndex == current)")
        player.dropFromQueue(at: IndexSet((current + 2)...(current + 3)))
        await SongDrops.playNext([.songs(songs)], player: player, account: window.account, toasts: window.toasts)
        note("drop 2 songs on the bar: next is the first \(player.queue.indices.contains(current + 1) && player.queue[current + 1].id == songs[0].id)")
        player.dropFromQueue(at: IndexSet((current + 1)...(current + 2)))
        note("queue put back: \(player.queue.count == count)")
    }

    // MARK: A link

    private static func link(_ window: Window) async {
        guard let album = window.library.allAlbums.dropFirst(3).first else { return }
        window.navigation.select(.home)
        try? await Task.sleep(for: .milliseconds(500))
        openURL("navinx://album/\(album.id)")
        try? await Task.sleep(for: .seconds(2))
        if case .album(let shown)? = window.navigation.path.last {
            note("link navinx://album/<id>: album page \(shown.id == album.id)")
        } else {
            note("link navinx://album/<id>: no album page")
        }
        openURL("navinx://search?q=check")
        try? await Task.sleep(for: .seconds(1))
        note("link navinx://search: Search \(window.navigation.item == .search)")
    }

    /// The system's "open this link" event, handed to the app's own handler (as when another app opens it).
    private static func openURL(_ text: String) {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: .currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: text), forKeyword: keyDirectObject)
        guard let raw = event.aeDesc else { return }
        var reply = AppleEvent()
        let refCon = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)
        defer { refCon.deallocate() }
        NSAppleEventManager.shared().dispatchRawAppleEvent(raw, withRawReply: &reply, handlerRefCon: refCon)
    }

    // MARK: Spotlight

    private static func spotlight(_ window: Window) async {
        var mark = UserDefaults.standard.string(forKey: "spotlight_indexed")
        note("spotlight: indexed mark set \(mark != nil), index available \(CSSearchableIndex.isIndexingAvailable())")
        if mark == nil, let active = window.account.active {
            let saved = await LibraryCache.standard.load(key: active.id.uuidString, account: active.accountKey.mark)
            note("spotlight: saved library \(saved != nil)")
            SpotlightIndex.refresh(profileID: active.id.uuidString, account: active.accountKey.mark)
            try? await Task.sleep(for: .seconds(20))
            mark = UserDefaults.standard.string(forKey: "spotlight_indexed")
            note("spotlight: after a refresh, mark set \(mark != nil)")
            if mark == nil, let album = window.library.allAlbums.first {
                do {
                    try await CSSearchableIndex.default().indexAppEntities([AlbumEntity(id: album.id, name: album.name, artist: album.artist, artwork: nil)])
                    note("spotlight: one album indexed directly")
                } catch {
                    let error = error as NSError
                    note("spotlight: indexing refused \(error.domain) \(error.code)")
                }
            }
        }
    }

    // MARK: No window

    private static func reopen(_ window: Window) async {
        window.mainWindow()?.close()
        try? await Task.sleep(for: .seconds(1))
        note("main window closed: shown \(MainWindowOpener.shared.isMainWindowShown), app running, player kept \(window.player.currentSong != nil)")
        _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false)
        try? await Task.sleep(for: .seconds(2))
        note("Dock click with no window: main window shown \(MainWindowOpener.shared.isMainWindowShown)")
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MainWindowScene.id) == true }?.close()
        try? await Task.sleep(for: .seconds(1))
        DockMenu.run(.likedSongs)
        try? await Task.sleep(for: .seconds(3))
        note("Dock › Liked Songs with no window: main window shown \(MainWindowOpener.shared.isMainWindowShown), page taken \(AppNavigator.shared.pending == nil)")
    }
}
#endif
