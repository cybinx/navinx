#if DEBUG
import AppCore
import AppKit
import Lyrics
import PlaybackKit
import SubsonicKit
import SwiftUI

/// M5's one check of the player (debug builds only): `-PlayerCheck` drives the window's player once signed in and
/// prints states and counts only, never a name. The views' own lines come through `pageNote` (`-PageCheck`'s printer,
/// which this turns on too). Writes: `api`'s favourite toggled and put back; playing sends now-playing, the saved
/// queue and scrobbles as any play does. The volume, shuffle and repeat are put back; the music is left paused.
@MainActor
enum PlayerCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-PlayerCheck") }

    struct Window {
        let panes: PlayerPanes
        let player: PlayerModel
        let library: LibraryModel
        let account: AccountModel
        let downloads: DownloadModel
        let lyrics: LyricsFeed
        let openWindow: OpenWindowAction
        let mainWindow: () -> NSWindow?
    }

    private static var hasRun = false

    static func note(_ line: String) {
        print("PlayerCheck \(line)")
        fflush(stdout)
    }

    static func runIfAsked(_ window: Window) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        await window.library.loadLibraryIfNeeded()
        try? await Task.sleep(for: .seconds(2))
        // Its own task: the window's is cancelled when the check closes the window.
        Task { await run(window) }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func run(_ window: Window) async {
        let player = window.player
        let lyrics = window.lyrics
        guard let client = window.account.client else { return note("not online: stopped") }
        let startVolume = player.volume
        let startShuffle = player.isShuffled
        let startRepeat = player.repeatMode
        if startShuffle { player.toggleShuffle() }
        // No lookup question during the check (it would wait for a click); the setting itself is untouched.
        lyrics.hasAskedLookup = true

        // A song with synced lyrics from the server (no LRCLIB unless the owner allowed it): up to 40 tries.
        let pool = window.library.allSongs.shuffled().prefix(40)
        var found: (song: Song, lines: [LyricLine])?
        var tries = 0
        for song in pool {
            tries += 1
            let lines = await LyricsLoader(client: client, lrclib: .shared, usesLRCLib: { LyricsSettings.usesLRCLib }, saved: { _ in nil })
                .lines(songID: song.id, artist: song.artist, title: song.title)
            if !LyricsTimeline(lines: lines).isUnsynced, lines.count >= 6 {
                found = (song, lines)
                break
            }
        }
        note("synced lyrics found: \(found != nil) after \(tries) songs")
        guard let found else { return }

        // The queue: the lyric song and five others.
        let others = Array(window.library.allSongs.filter { $0.id != found.song.id }.shuffled().prefix(5))
        let list = [found.song] + others
        player.playSong(found.song, playlist: list)
        await wait(3)
        note("queue count=\(player.queue.count) current=\(player.currentIndex) playing=\(player.isPlaying)")

        // Group 2: the pane on its Lyrics face; the lines follow the time.
        window.panes.face = .lyrics
        window.panes.showsPane = true
        await wait(3)
        note("pane shown=\(window.panes.showsPane) face=lyrics lines=\(lyrics.lines?.count ?? -1) for current=\(lyrics.songID == found.song.id) wake held=\(lyrics.holdsWake)")
        let timeline = LyricsTimeline(lines: found.lines)
        for pick in [2, 5] where found.lines.indices.contains(pick) {
            let start = found.lines[pick].start
            // A click on a line seeks to its start (`LyricsLines.clicked`).
            player.seek(to: start + 0.2)
            await wait(1.5)
            let expected = timeline.moment(at: player.position).item.map(String.init) ?? "none"
            note("seek to line \(pick): position \(Int(player.position))s, timeline item \(expected) (the view's line is the pageNote above)")
        }

        // The queue's edits (the pane's actions run these with the rows' places).
        window.panes.face = .queue
        await wait(1)
        let ids = list.map(\.id)
        player.reorderQueue(from: 5, to: 1)
        note("reorder last to second: order matches \(player.queue.map(\.id) == [ids[0], ids[5], ids[1], ids[2], ids[3], ids[4]])")
        player.dropFromQueue(at: IndexSet([2, 3]))
        note("remove two: count=\(player.queue.count) current kept=\(player.currentSong?.id == ids[0]) playing=\(player.isPlaying)")
        // Add to Queue lands in the user's queue right after the current song, ahead of the list (N88, D364);
        // "Next in Queue"'s Clear takes only those, the header's Clear everything after the current song.
        let beforeQueue = player.queue.count
        player.queueUpAll(Array(others.prefix(2)))
        let queued = player.playQueue.queuedRange
        note("add to queue: queued=\(queued.count) right after the current \(queued.lowerBound == player.currentIndex + 1) order \(player.queue[queued].map(\.id) == others.prefix(2).map(\.id))")
        player.clearQueued()
        note("clear next in queue: count back \(player.queue.count == beforeQueue) queued=\(player.playQueue.queuedRange.count) current kept=\(player.currentSong?.id == ids[0])")
        player.queueUpAll(Array(others.prefix(2)))
        player.clearUpcoming()
        note("clear next in queue and up next: count=\(player.queue.count) current kept=\(player.currentSong?.id == ids[0]) playing=\(player.isPlaying)")
        player.queueUpAll(others)
        await wait(1)

        // Group 1: the bar's volume, shuffle, repeat and heart.
        player.setVolume(0.3)
        note("volume set 0.3 -> \(player.volume)")
        player.toggleMute()
        note("mute -> \(player.volume), unmute -> \({ player.toggleMute(); return player.volume }())")
        player.setVolume(startVolume)
        player.toggleShuffle()
        note("shuffle -> \(player.isShuffled)")
        player.toggleShuffle()
        player.toggleRepeat()
        note("repeat -> \(player.repeatMode)")
        player.changeRepeat(startRepeat)
        let starred = player.currentSong?.starred ?? false
        await player.toggleFavorite()
        await wait(2)
        let flipped = player.currentSong?.starred ?? false
        await player.toggleFavorite()
        await wait(2)
        note("favourite \(starred) -> \(flipped) -> back \(player.currentSong?.starred ?? false)")
        player.armSleepTimer(.minutes(5))
        note("sleep timer armed: \(player.sleepTimerDeadline != nil)")
        player.armSleepTimer(.off)

        // Group 3: the full player, closed by Esc.
        window.panes.showsPane = false
        window.panes.showsFullPlayer = true
        await wait(2)
        note("full player shown=\(window.panes.showsFullPlayer) aside=\(String(describing: window.panes.fullAside))")
        if let main = window.mainWindow() {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: main.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                    isARepeat: false, keyCode: 53
                ) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        await wait(1.5)
        note("after Esc: full player shown=\(window.panes.showsFullPlayer)")

        // Group 4: the mini player, which outlives the main window.
        window.openWindow(id: MiniPlayerWindow.id)
        await wait(2)
        let mini = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(MiniPlayerWindow.id) == true }
        note("mini player open=\(mini?.isVisible ?? false) frame kept by name=\(mini?.frameAutosaveName.isEmpty == false)")
        UserDefaults.standard.set(true, forKey: MiniPlayerWindow.onTopKey)
        await wait(0.5)
        note("keep on top -> level floating=\(mini?.level == .floating)")
        UserDefaults.standard.set(false, forKey: MiniPlayerWindow.onTopKey)
        await wait(0.5)
        let before = player.position
        let main = window.mainWindow()
        main?.performClose(nil)
        await wait(3)
        note("main window closed: main visible=\(main?.isVisible ?? false), mini visible=\(mini?.isVisible ?? false), playing=\(player.isPlaying), moved \(player.position > before)")
        // Moved a point: AppKit writes the frame under the window's autosave name (SwiftUI's), read at the next open.
        if let mini {
            mini.setFrameOrigin(NSPoint(x: mini.frame.minX + 1, y: mini.frame.minY))
            await wait(1)
            note("mini player frame saved=\(UserDefaults.standard.string(forKey: "NSWindow Frame \(mini.frameAutosaveName)") != nil)")
        }
        mini?.performClose(nil)
        await wait(1)
        note("mini closed: playing=\(player.isPlaying)")
        window.openWindow(id: MainWindowScene.id)
        player.pause()
        if startShuffle != player.isShuffled { player.toggleShuffle() }
        note("done: paused, volume back=\(player.volume == startVolume)")
    }
}
#endif
