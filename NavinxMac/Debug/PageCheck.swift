import AppCore
import AppKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// A page's line for M4's check (debug builds only, with `-PageCheck`); nothing in a release build.
func pageNote(_ text: @autoclosure () -> String) {
    #if DEBUG
    PageCheck.note(text())
    #endif
}

#if DEBUG
/// M4's one check of the pages (debug builds only): `-PageCheck` walks the window through each page once
/// signed in, and the pages print what they loaded (`pageNote`). Counts and states only, never a name. The
/// writes are `api`'s own and undone: a throwaway playlist made and deleted, a favourite toggled back, a
/// download removed.
@MainActor
enum PageCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-PageCheck") }

    static func note(_ line: String) {
        // M5's `-PlayerCheck` prints the pages' lines too (the lyrics' line, the mini player's window).
        guard isAsked || PlayerCheck.isAsked || PartsCheck.isAsked else { return }
        print("PageCheck \(line)")
        fflush(stdout)
    }

    struct Window {
        let navigation: WindowNavigation
        let library: LibraryModel
        let account: AccountModel
        let player: PlayerModel
        let downloads: DownloadModel
        let searchText: Binding<String>
        let hubShown: Bool
    }

    private static var hasRun = false

    static func runIfAsked(_ window: Window) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        try? await Task.sleep(for: .seconds(2))
        await run(window)
    }

    private static func step(_ window: Window, _ item: SidebarItem, wait: Double = 4) async {
        window.navigation.select(item)
        try? await Task.sleep(for: .seconds(wait))
    }

    private static func open(_ window: Window, _ route: LibraryRoute, wait: Double = 4) async {
        window.navigation.open(route)
        try? await Task.sleep(for: .seconds(wait))
    }

    private static func run(_ window: Window) async {
        let library = window.library
        let player = window.player
        await library.loadLibraryIfNeeded()
        // An earlier check stopped half-way may have left its throwaway playlist: `api`'s own, deleted.
        for left in library.playlists where left.name.hasPrefix("Navinx M4 check") {
            try? await library.deletePlaylist(id: left.id)
            note("removed a throwaway playlist left by an earlier check")
        }
        note("library albums=\(library.allAlbums.count) songs=\(library.allSongs.count) artists=\(library.artists.count) playlists=\(library.playlists.count)")

        // Group 3: the browse lists and the Library's pages.
        await step(window, .albums)
        await step(window, .artists)
        await step(window, .songs, wait: 6)
        await step(window, .liked)
        await step(window, .downloaded)
        await step(window, .allPlaylists)
        window.navigation.open(.history, on: .home)
        try? await Task.sleep(for: .seconds(6))
        await open(window, .latestReleases)

        // Group 2: an album, its artist, a playlist.
        guard let client = window.account.client else { note("no client: stopping"); return }
        let album = library.allAlbums.first { ($0.songCount ?? 0) >= 3 } ?? library.allAlbums.first
        if let album {
            window.navigation.open(.album(album), on: .albums)
            try? await Task.sleep(for: .seconds(4))
            note("album pushed: path \(window.navigation.path.count)")
            if let artistID = album.artistID {
                note("artist push: path before \(window.navigation.path.count)")
                await open(window, .artist(Artist(id: artistID, name: album.artist ?? "")), wait: 20)
                note("artist push: path after \(window.navigation.path.count)")
            } else {
                note("artist push: the album has no artist ID")
            }
            // Back to the album for the song checks.
            window.navigation.goBack()
            try? await Task.sleep(for: .seconds(2))
            note("back: path \(window.navigation.path.count)")
            window.navigation.goForward()
            try? await Task.sleep(for: .seconds(4))
            note("forward: path \(window.navigation.path.count)")
            if ProcessInfo.processInfo.arguments.contains("-PageCheckShort") { note("done"); return }
            window.navigation.goBack()
            try? await Task.sleep(for: .seconds(2))
            // A double-click or Return on the third row plays the album from it (`songListActions`'s action).
            if let full = try? await client.album(id: album.id), full.songs.count >= 3 {
                player.play(full.songs, from: 2, isOffline: false, downloads: window.downloads)
                try? await Task.sleep(for: .seconds(3))
                note("play from row 3: current is row 3 \(player.currentSong?.id == full.songs[2].id), queue=\(player.queue.count) of \(full.songs.count)")
                await space(player)
                player.pause()
                // The song menu's Liked Songs, toggled and back.
                let song = full.songs[0]
                let before = player.latest(song).starred
                try? await player.toggleFavorite(for: song)
                let flipped = player.latest(song).starred
                try? await player.toggleFavorite(for: song)
                note("song menu Liked Songs: flipped \(flipped != before), back \(player.latest(song).starred == before)")
                // Song Info's sections.
                note("song info sections: \(SongInfoLogic.groups(for: song, downloadedAt: Date()).map(\.title).joined(separator: ","))")
                // The song menu's Download, then Downloaded (the row's mark), then removed.
                if !window.downloads.isDownloaded(song.id) {
                    window.downloads.downloadSong(song)
                    var downloaded = false
                    for _ in 0..<60 where !downloaded {
                        try? await Task.sleep(for: .milliseconds(500))
                        downloaded = window.downloads.isDownloaded(song.id)
                    }
                    note("song menu Download: downloaded \(downloaded)")
                    window.downloads.removeSong(song.id)
                    note("song menu Remove Download: gone \(!window.downloads.isDownloaded(song.id))")
                }
            }
        }
        await playlistWrites(window, client: client)
        await groupFour(window)
        window.navigation.select(.home)
        note("done")
    }

    /// Group 4 and 5: Home, New, Search typed letter by letter, a misspelling, Missing Music, the server's tab.
    private static func groupFour(_ window: Window) async {
        await step(window, .home, wait: 6)
        await step(window, .new, wait: 10)
        await step(window, .search, wait: 2)
        // Letters of an artist's name from the library, one at a time (counts printed, never the words).
        if let name = window.library.artists.map(\.name).first(where: { $0.count >= 6 && $0.allSatisfy { $0.isLetter || $0 == " " } }) {
            for length in 1...4 {
                window.searchText.wrappedValue = String(name.prefix(length))
                try? await Task.sleep(for: .seconds(2))
            }
            // Two letters swapped: "Did you mean …?" (C106).
            var letters = Array(name)
            letters.swapAt(1, 2)
            window.searchText.wrappedValue = String(letters)
            try? await Task.sleep(for: .seconds(5))
            window.searchText.wrappedValue = ""
            try? await Task.sleep(for: .seconds(2))
        }
        window.navigation.open(.missingMusic, on: .allPlaylists)
        try? await Task.sleep(for: .seconds(3))
        note("server tab shown: \(window.navigation.item == .hub ? "selected" : "not selected"); offered \(window.hubShown)")
        if window.hubShown { await step(window, .hub, wait: 6) }
    }

    /// Space plays and pauses with no text field focused (`SpaceBarPlayback`): a key press posted to the window.
    private static func space(_ player: PlayerModel) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(nil)
        let wasPlaying = player.isPlaying
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                isARepeat: false, keyCode: 49
            ) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        try? await Task.sleep(for: .seconds(1))
        note("space: was playing \(wasPlaying), now playing \(player.isPlaying)")
    }

    /// A throwaway playlist of `api`'s: made, three songs added, the duplicate check, the page's reorder and
    /// removal (its own write queue, through `PageCheckRequest`), renamed and deleted.
    private static func playlistWrites(_ window: Window, client: SubsonicClient) async {
        let library = window.library
        let name = "Navinx M4 check \(Int(Date().timeIntervalSince1970))"
        do {
            try await library.createPlaylist(name: name)
        } catch {
            note("playlist create failed")
            return
        }
        guard let made = library.playlists.first(where: { $0.name == name }) else { note("playlist not listed"); return }
        let songs = Array(library.allSongs.prefix(3))
        guard songs.count == 3 else { return }
        do {
            try await client.addToPlaylist(id: made.id, songIDs: songs.map(\.id))
            let existing = try await client.playlist(id: made.id).songs ?? []
            note("add to playlist: 3 added \(existing.count == 3), duplicate found \(PlaylistMembership.contains(songs[0], in: existing))")
            window.navigation.select(.playlist(made.id))
            try? await Task.sleep(for: .seconds(4))
            // The page's drag: the first song to the end.
            PageCheckRequest.shared.send(.move(from: 0, to: 3))
            try? await Task.sleep(for: .seconds(3))
            let moved = try await client.playlist(id: made.id).songs ?? []
            note("drag reorder: order \(moved.map(\.id) == [songs[1].id, songs[2].id, songs[0].id])")
            // The Delete key's removal (after the question): the first song.
            PageCheckRequest.shared.send(.remove(index: 0))
            try? await Task.sleep(for: .seconds(3))
            let removed = try await client.playlist(id: made.id).songs ?? []
            note("delete key: left \(removed.map(\.id) == [songs[2].id, songs[0].id])")
            try await library.renamePlaylist(id: made.id, to: name + " renamed")
            note("rename: \(library.playlists.contains { $0.name == name + " renamed" })")
        } catch {
            note("playlist writes failed: \(error.localizedDescription.count) chars")
        }
        window.navigation.select(.home)
        try? await library.deletePlaylist(id: made.id)
        note("delete: gone \(!library.playlists.contains { $0.id == made.id })")
    }
}

/// What the check asks of the playlist page shown (its own code paths for a drag and a confirmed Delete).
@MainActor @Observable
final class PageCheckRequest {
    enum Request: Equatable {
        case move(from: Int, to: Int)
        case remove(index: Int)
    }

    static let shared = PageCheckRequest()
    private(set) var request: Request?
    private(set) var serial = 0

    func send(_ request: Request) {
        self.request = request
        serial += 1
    }
}
#endif
