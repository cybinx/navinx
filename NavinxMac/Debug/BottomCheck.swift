#if DEBUG
import AppCore
import AppKit
import HubKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// M10's one check (debug builds only): `-BottomCheck` plays a song, then (1) scrolls a few pages to their end and
/// prints where the last row's bottom sits against the player bar's top, and (2) samples the level bars while it
/// plays. Counts, states and points only, never a name. Writes: none but what playing sends (now playing, the saved
/// queue); the music is left paused.
@MainActor
enum BottomCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-BottomCheck") }

    /// The level bars' hand-overs to Core Animation (`LevelPacer`, M12), so the check sees whether they move.
    static var barTicks = 0

    struct Window {
        let navigation: WindowNavigation
        let library: LibraryModel
        let account: AccountModel
        let player: PlayerModel
        let panes: PlayerPanes
        let meter: LevelMeter?
        let scrollMemory: ScrollMemory
    }

    private static var hasRun = false

    static func note(_ line: String) {
        print("BottomCheck \(line)")
        fflush(stdout)
    }

    static func runIfAsked(_ window: Window) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        await window.library.loadLibraryIfNeeded()
        try? await Task.sleep(for: .seconds(2))
        Task { await run(window) }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func run(_ window: Window) async {
        let player = window.player
        let songs = Array(window.library.allSongs.shuffled().prefix(6))
        guard let first = songs.first else { return note("no songs: stopped") }
        player.playSong(first, playlist: songs)
        await wait(4)
        note("playing \(player.isPlaying) bar shown \(player.currentSong != nil)")

        await levels(window)

        // The pages: each scrolled to its end.
        let items: [SidebarItem] = [.songs, .albums, .artists, .home, .new, .liked, .allPlaylists, .search]
        for item in items {
            window.navigation.select(item)
            await wait(item == .home || item == .new ? 6 : 3)
            await measure(window, String(describing: item))
        }
        if let album = window.library.allAlbums.max(by: { ($0.songCount ?? 0) < ($1.songCount ?? 0) }) {
            window.navigation.open(.album(album))
            await wait(4)
            await measure(window, "album")
        }
        if let artist = window.library.artists.max(by: { ($0.albumCount ?? 0) < ($1.albumCount ?? 0) }) {
            window.navigation.open(.artist(artist))
            await wait(5)
            await measure(window, "artist")
        }
        // The pane open beside the Songs table.
        window.navigation.select(.songs)
        window.panes.showsPane = true
        await wait(3)
        await measure(window, "songs+pane")
        window.panes.showsPane = false

        // Back keeps the scroll (M6): Songs scrolled halfway, Albums, then Back.
        window.navigation.select(.songs)
        await wait(3)
        if let scroll = window.scrollMemory.pageScrollView(), let document = scroll.documentView {
            let half = (document.frame.height / 2).rounded()
            scroll.contentView.scroll(to: NSPoint(x: 0, y: half))
            scroll.reflectScrolledClipView(scroll.contentView)
            await wait(0.5)
            window.navigation.select(.albums)
            await wait(3)
            window.navigation.goBack()
            await wait(4)
            let back = window.scrollMemory.pageScrollView()?.contentView.bounds.origin.y ?? -1
            note("scroll memory: left at \(Int(half)), back at \(Int(back))")
        }
        sidebar(window)
        player.pause()
        note("done")
    }

    /// The level bars: whether the song's levels came, how they change, and whether the bars redraw.
    private static func levels(_ window: Window) async {
        let player = window.player
        guard let song = player.currentSong else { return note("levels: no song") }
        guard let meter = window.meter else { return note("levels: no meter in the environment") }
        let fetch = try? await LevelPreloader.fetch(song.id, client: window.account.client, profile: window.account.active?.id)
        let kind: String = switch fetch {
        case .levels(let data): "levels (\(data.count) bytes)"
        case .none?: "none"
        case .unavailable?: "unavailable"
        case .failed?: "failed"
        case nil: "threw"
        }
        note("levels fetch for the playing song: \(kind)")
        if let client = window.account.client {
            let config = client.config
            let base = client.baseURL.absoluteString
            let place = base.hasPrefix(config.normalizedURL) ? "main"
                : config.normalizedHomeNetworkURL.map { base.hasPrefix($0) } == true ? "home" : "other"
            let signed = client.signedLoginQuery(for: MeterClient.url(base: client.baseURL, songID: song.id)) != nil
            note("address in use: \(place) (\(client.baseURL.scheme ?? "?")), home address set \(config.normalizedHomeNetworkURL != nil), signed login \(signed)")
            for (label, address) in [("in use", client.baseURL), ("main", URL(string: config.normalizedURL))] {
                guard let address, let login = client.signedLoginQuery(for: MeterClient.url(base: address, songID: song.id)) else {
                    note("light at \(label): no signed login"); continue
                }
                let hubAccount = HubAccount(
                    baseURL: address, username: config.username, login: login,
                    loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: window.account.active?.id)
                )
                let light = await MeterClient(account: hubAccount).light()
                let answer = (try? await MeterClient(account: hubAccount).levels(songID: song.id)).map { "\($0)".prefix(12) } ?? "threw"
                note("light at \(label): \(light), levels \(answer)")
            }
            // Another address of the same server, given by the run (never kept): the levels there, as this login.
            if let other = ProcessInfo.processInfo.environment["BOTTOMCHECK_OTHER"] {
                var otherConfig = config
                otherConfig.serverURL = other
                otherConfig.homeNetworkURL = nil
                let otherClient = try? SubsonicClient(config: otherConfig, coverArtSalt: client.coverArtSalt)
                let fetched = try? await LevelPreloader.fetch(song.id, client: otherClient, profile: window.account.active?.id)
                let shown: String = switch fetched {
                case .levels(let data): "levels (\(data.count) bytes)"
                case .none?: "none"
                case .unavailable?: "unavailable"
                case .failed?: "failed"
                case nil: "threw"
                }
                note("levels at the other address: \(shown)")
            }
        }
        let ticksBefore = barTicks
        var samples: [String] = []
        for _ in 0..<6 {
            await wait(0.5)
            if let real = meter.sample(songID: song.id, at: player.playbackTime, date: .now) {
                let l = real.levels
                samples.append(String(format: "%.2f/%.2f/%.2f w%.1f", l[0], l[1], l[2], real.weight))
            } else {
                samples.append("nil")
            }
        }
        note("levels samples at t=\(Int(player.playbackTime))s: \(samples.joined(separator: ", "))")
        note("bars handed to Core Animation \(barTicks - ticksBefore) times in 3 s (playing \(player.isPlaying))")
    }

    /// The sidebar's list: its scroll view's bottom and inset (the Settings row sits under the list, M9).
    private static func sidebar(_ window: Window) {
        guard let content = window.scrollMemory.window?.contentView else { return }
        var splits: [NSSplitView] = []
        func visit(_ view: NSView) {
            if let split = view as? NSSplitView, split.arrangedSubviews.count >= 2 { splits.append(split) }
            view.subviews.forEach(visit)
        }
        visit(content)
        guard let part = splits.first?.arrangedSubviews.first else { return note("sidebar: no split") }
        let partBottom = part.convert(NSPoint(x: 0, y: part.isFlipped ? part.bounds.height : 0), to: nil).y
        var lists: [NSScrollView] = []
        func find(_ view: NSView) {
            if let scroll = view as? NSScrollView { lists.append(scroll) }
            view.subviews.forEach(find)
        }
        find(part)
        let list = lists.max { $0.frame.height < $1.frame.height }
        let listBottom = list.map { $0.convert(NSPoint(x: 0, y: $0.isFlipped ? $0.bounds.height : 0), to: nil).y } ?? -1
        note("sidebar: column bottom \(Int(partBottom)), list bottom \(Int(listBottom)), list inset bottom \(Int(list?.contentInsets.bottom ?? -1))")
    }

    /// The page's last row against the bar: the scroll view moved to its end, then its document's bottom (or a
    /// table's last row) in window points, from the window's bottom edge. The bar's glass top is at
    /// `PlayerBar.height - 8`.
    private static func measure(_ window: Window, _ name: String) async {
        guard let scroll = window.scrollMemory.pageScrollView(), let document = scroll.documentView else {
            return note("\(name): no scroll view")
        }
        let clip = scroll.contentView
        // A list measures its rows as they show, so its height can grow on the way down: to the end until it holds.
        for _ in 0..<5 {
            let end = document.frame.height + scroll.contentInsets.bottom - clip.bounds.height
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(end, -scroll.contentInsets.top)))
            scroll.reflectScrolledClipView(clip)
            await wait(0.4)
            if abs(document.frame.height + scroll.contentInsets.bottom - clip.bounds.height - clip.bounds.origin.y) < 1 { break }
        }
        var lastBottom: CGFloat
        var what = "document"
        if let table = document as? NSTableView, table.numberOfRows > 0 {
            let row = table.rect(ofRow: table.numberOfRows - 1)
            lastBottom = table.convert(NSPoint(x: 0, y: row.maxY), to: nil).y
            what = "row \(table.numberOfRows)"
        } else {
            lastBottom = document.convert(NSPoint(x: 0, y: document.isFlipped ? document.frame.height : 0), to: nil).y
        }
        let barTop = PlayerBar.height - 8
        let scrollBottom = scroll.convert(NSPoint(x: 0, y: scroll.isFlipped ? scroll.bounds.height : 0), to: nil).y
        note("\(name): \(what) bottom at \(Int(lastBottom)) pt, bar top \(Int(barTop)), clear \(lastBottom >= barTop); scroll view bottom \(Int(scrollBottom)), inset bottom \(Int(scroll.contentInsets.bottom)), doc \(Int(document.frame.height))")
    }
}
#endif
