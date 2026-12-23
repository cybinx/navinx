import AppCore
import AppKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// A row of a song list: a song by its place in the page's list (a playlist can hold a song twice), or a
/// playlist's missing song (C79).
enum SongListID: Hashable {
    case song(Int)
    case missing(UUID)

    var index: Int? {
        if case .song(let index) = self { index } else { nil }
    }
}

/// Which columns a page's song list shows (the iPhone row's `showsArtwork`, `showsTrackNumber`, `showsArtist`,
/// `showsAlbum`), laid out as the Mac's columns: #, title, artist, album, time.
struct SongColumns {
    var showsArtwork = true
    var showsTrackNumber = false
    var showsArtist = true
    var showsAlbum = true

    static let album = SongColumns(showsArtwork: false, showsTrackNumber: true, showsArtist: true, showsAlbum: false)
    static let mixed = SongColumns()
}

/// A song row (the iPhone's `SongRow` laid out in columns): the playing song with the level bars and in the
/// accent, the downloaded mark after the title, greyed offline when it isn't downloaded (D52). The row's ⋯
/// shows when the pointer comes near it (and is only built then, M18, M19; VoiceOver has its items as the row's
/// actions); a right-click, a double-click and Return are the list's (`songListActions`).
struct SongListRow: View {
    let song: Song
    /// The # column: the track number or the place in the list.
    var number: Int?
    var columns: SongColumns

    // Optional: a list cell can be updated once more after its list left the window, without the window's objects
    // (M10; a required one crashed the Songs table's cells).
    @Environment(PlayerModel.self) private var player: PlayerModel?
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(DownloadModel.self) private var downloads: DownloadModel?
    @Environment(\.songDragSource) private var dragSource
    /// The ⋯'s state, read only by `SongOptionsSlot`: the pointer coming and going doesn't make the row again.
    @State private var optionsSpot = SongOptionsSpot()

    var body: some View {
        if let player, let account, let downloads {
            row(player: player, account: account, downloads: downloads)
        }
    }

    private func row(player: PlayerModel, account: AccountModel, downloads: DownloadModel) -> some View {
        let isCurrent = player.currentSong?.id == song.id
        let isUnavailable = account.isOffline && !downloads.isDownloaded(song.id)
        return HStack(spacing: 12) {
            leading(isCurrent: isCurrent, isPlaying: player.isPlaying)
            HStack(spacing: 5) {
                Text(song.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                if downloads.isDownloaded(song.id) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.gray)
                        .accessibilityLabel("Downloaded")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if columns.showsArtist {
                Text(song.artist ?? "")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if columns.showsAlbum {
                Text(song.album ?? "")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 0) {
                Text(song.duration == nil ? "" : song.formattedDuration)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Palette.secondaryText)
                    .frame(width: 44, alignment: .trailing)
                // Near the ⋯ (M19): the 12 pt gap before it and its own place, the row's height; the pointer there
                // brings the real menu. `onHover`, not `onContinuousHover`: the latter ended over the menu's AppKit
                // button, so the menu came and went.
                HStack(spacing: 0) {
                    Color.clear.frame(width: 12)
                    SongOptionsSlot(song: song, spot: optionsSpot)
                        .frame(width: 22)
                }
                .contentShape(.rect)
                .onHover { SongOptionsReach.shared.pointer(near: $0, spot: optionsSpot) }
            }
        }
        .frame(height: columns.showsArtwork ? 44 : 30)
        .contentShape(.rect)
        .opacity(isUnavailable ? 0.4 : 1)
        .onDisappear { SongOptionsReach.shared.left(optionsSpot) }
        // The ⋯'s items for VoiceOver on every row, hovered or not: the same list as the menu.
        .accessibilityElement(children: .combine)
        .accessibilityActions { SongMenuItems(song: song) }
        .selectionDisabled(isUnavailable)
        .songDrag(dragSource.map { source in { source.payload(song) } })
    }

    @ViewBuilder
    private func leading(isCurrent: Bool, isPlaying: Bool) -> some View {
        if columns.showsArtwork {
            AlbumArtwork(coverArt: song.coverArt, size: 36, cornerRadius: 4)
                .overlay {
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.5))
                        LevelBars(color: .white, isPlaying: isPlaying)
                    }
                }
        } else {
            Group {
                if isCurrent {
                    LevelBars(color: Palette.accent, isPlaying: isPlaying)
                } else if let number {
                    Text(String(number))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .frame(width: 26, alignment: .trailing)
        }
    }
}

/// A row's ⋯: the real `Menu` while the pointer is near it, else an empty place of the same width (M18, M19). A
/// hidden `Menu` in every row is a real AppKit pop-up laid out on every scroll frame; this is the only view that
/// reads `spot`, so the ⋯ coming and going makes nothing else again.
private struct SongOptionsSlot: View {
    let song: Song
    let spot: SongOptionsSpot

    var body: some View {
        if spot.isShown {
            Menu {
                SongMenuItems(song: song)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Song options")
        } else {
            Color.clear
        }
    }
}

/// One row's ⋯: shown or not (`SongOptionsReach` decides).
@MainActor
@Observable
final class SongOptionsSpot {
    fileprivate(set) var isShown = false
}

/// The app's one watch over the rows' ⋯ (M19, D360): the pointer is near one ⋯ at a time. A ⋯ shows at once when
/// the pointer **moved** to it; when a scroll brought the row under a still pointer, only after the pointer has
/// rested there for `rest`, so rows sliding under the pointer build no menu. It hides when the pointer leaves, but
/// not while a menu is open (the pointer is on the menu then); it hides when that menu closes.
@MainActor
final class SongOptionsReach {
    static let shared = SongOptionsReach()

    /// How long a still pointer rests on a ⋯ a scroll brought under it before it shows.
    static let rest: TimeInterval = 0.15

    private weak var shown: SongOptionsSpot?
    private weak var waiting: SongOptionsSpot?
    /// The pointer's place on screen when it last reached a ⋯: unchanged means a scroll moved the row, not the pointer.
    private var lastPointer: NSPoint?
    private var menuOpen = false
    private var leftWhileOpen = false
    /// One timer for the app, moved rather than made again (a row passes every few frames in a fast scroll).
    private var timer: Timer?

    private init() {
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SongOptionsReach.shared.menuOpen = true }
        }
        _ = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SongOptionsReach.shared.menuClosed() }
        }
    }

    /// The pointer came near a row's ⋯ (`near`) or left it.
    func pointer(near: Bool, spot: SongOptionsSpot) {
        guard near else {
            left(spot)
            return
        }
        // Against the last arrival, not the last leaving: one move leaves a row's ⋯ and reaches the next one's at the
        // same place, and a scroll does the same with a still pointer.
        let location = NSEvent.mouseLocation
        let moved = lastPointer.map { abs($0.x - location.x) + abs($0.y - location.y) > 0.5 } ?? true
        lastPointer = location
        if shown === spot { return }
        if moved {
            show(spot)
        } else if waiting !== spot {
            waiting = spot
            restTimer().fireDate = Date(timeIntervalSinceNow: Self.rest)
        }
    }

    /// The pointer left the row's ⋯, or the row left the list.
    func left(_ spot: SongOptionsSpot) {
        if waiting === spot {
            waiting = nil
            timer?.fireDate = .distantFuture
        }
        if shown === spot {
            if menuOpen { leftWhileOpen = true } else { hide() }
        }
    }

    private func show(_ spot: SongOptionsSpot) {
        if shown !== spot { shown?.isShown = false }
        shown = spot
        spot.isShown = true
        waiting = nil
        leftWhileOpen = false
        timer?.fireDate = .distantFuture
    }

    private func hide() {
        shown?.isShown = false
        shown = nil
        leftWhileOpen = false
    }

    private func menuClosed() {
        menuOpen = false
        if leftWhileOpen { hide() }
    }

    private func rested() {
        guard let spot = waiting else { return }
        show(spot)
    }

    private func restTimer() -> Timer {
        if let timer { return timer }
        let made = Timer(fire: .distantFuture, interval: 365 * 24 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { SongOptionsReach.shared.rested() }
        }
        RunLoop.main.add(made, forMode: .common)
        timer = made
        return made
    }
}

/// The columns' names over a song list (Apple Music's).
struct SongListColumnTitles: View {
    var columns: SongColumns

    var body: some View {
        HStack(spacing: 12) {
            if columns.showsArtwork {
                Color.clear.frame(width: 36, height: 1)
            } else {
                Text("#").frame(width: 26, alignment: .trailing)
            }
            Text("Title").frame(maxWidth: .infinity, alignment: .leading)
            if columns.showsArtist { Text("Artist").frame(maxWidth: .infinity, alignment: .leading) }
            if columns.showsAlbum { Text("Album").frame(maxWidth: .infinity, alignment: .leading) }
            Image(systemName: "clock").frame(width: 44, alignment: .trailing).accessibilityLabel("Time")
            Color.clear.frame(width: 22, height: 1)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.secondaryText)
        .padding(.vertical, 2)
    }
}

extension View {
    /// A song list's Mac behaviour: double-click or Return plays the list from that song (`onPlay` replaces it,
    /// Search's rows start a station); right-click is the song menu for one song, plus the page's own items
    /// (`extraItems`) for any selection; Delete runs `onDelete` with the selection when the page has one.
    /// The rows drag the selection or themselves onto a playlist, the bar or the queue (M7), unless `dragsSongs`
    /// is false (a playlist reordered by dragging). With the keyboard, the selection is the Song menu's.
    func songListActions(
        songs: [Song],
        selection: Binding<Set<SongListID>>,
        dragsSongs: Bool = true,
        onPlay: ((Int) -> Void)? = nil,
        onDelete: ((Set<SongListID>) -> Void)? = nil,
        onOpenMissing: ((UUID) -> Void)? = nil,
        @ViewBuilder extraItems: @escaping (Set<SongListID>) -> some View = { _ in EmptyView() }
    ) -> some View {
        modifier(SongListActions(
            songs: songs, selection: selection, dragsSongs: dragsSongs, onPlay: onPlay, onDelete: onDelete,
            onOpenMissing: onOpenMissing, extraItems: extraItems
        ))
    }

    /// Drags what `payload` makes, when there's one.
    @ViewBuilder
    func songDrag(_ payload: (() -> NavinxDrag)?) -> some View {
        if let payload {
            draggable(payload())
        } else {
            self
        }
    }

    /// A page's header as a list's first row: no selection, no separator, the page's own insets.
    func songListHeaderRow() -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
            .selectionDisabled()
    }
}

private struct SongListActions<Extra: View>: ViewModifier {
    let songs: [Song]
    @Binding var selection: Set<SongListID>
    let dragsSongs: Bool
    let onPlay: ((Int) -> Void)?
    let onDelete: ((Set<SongListID>) -> Void)?
    let onOpenMissing: ((UUID) -> Void)?
    let extraItems: (Set<SongListID>) -> Extra

    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.playlistPlayedFrom) private var playlistPlayedFrom

    func body(content: Content) -> some View {
        content
            .contextMenu(forSelectionType: SongListID.self) { ids in
                if ids.count == 1, let index = ids.first?.index, songs.indices.contains(index) {
                    SongMenuItems(song: songs[index])
                }
                extraItems(ids)
            } primaryAction: { ids in
                if ids.count == 1, case .missing(let id)? = ids.first {
                    onOpenMissing?(id)
                    return
                }
                guard let index = ids.compactMap(\.index).min() else { return }
                play(index)
            }
            .onDeleteCommand(perform: onDelete.map { delete in { delete(selection) } })
            .focusedValue(\.songList, SongListFocus(songs: selectedSongs))
            .environment(\.songDragSource, dragsSongs ? SongDragSource { [songs, selection] song in
                let picked = Self.songs(selection, in: songs)
                let dragged = picked.contains { $0.id == song.id } ? picked : [song]
                return DragBoard.drag(.songs(dragged))
            } : nil)
    }

    private var selectedSongs: [Song] { Self.songs(selection, in: songs) }

    /// The selected songs in the list's order.
    static func songs(_ selection: Set<SongListID>, in songs: [Song]) -> [Song] {
        selection.compactMap(\.index).sorted().filter { songs.indices.contains($0) }.map { songs[$0] }
    }

    private func play(_ index: Int) {
        if let onPlay {
            onPlay(index)
        } else {
            player.play(songs, from: index, isOffline: account.isOffline, downloads: downloads)
            // On a playlist's page, a play of it (D385); offline, only a downloaded song plays.
            if let playlistPlayedFrom, songs.indices.contains(index), !account.isOffline || downloads.isDownloaded(songs[index].id) {
                PlaylistPlays.record(playlistPlayedFrom, profile: account.active)
            }
        }
    }
}

/// Space plays and pauses while no text field has the keyboard (Apple Music's): one watch on the app's key
/// presses, for the windows that take it (the main window and the mini player, M7), not Settings, the recap's
/// window or a sheet.
@MainActor
final class SpaceBarPlayback {
    /// The app's one watch.
    static let shared = SpaceBarPlayback()

    private var monitor: Any?
    private var windows: [WeakWindow] = []

    private struct WeakWindow {
        weak var window: NSWindow?
    }

    /// Space in this window plays and pauses (found by `WindowReader`).
    func take(_ window: NSWindow) {
        windows.removeAll { $0.window == nil || $0.window === window }
        windows.append(WeakWindow(window: window))
    }

    func takes(_ window: NSWindow) -> Bool {
        windows.contains { $0.window === window }
    }

    func start(player: PlayerModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak player] event in
            guard event.keyCode == 49,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]).isEmpty,
                  let window = event.window, self?.takes(window) == true,
                  !(window.firstResponder is NSText), !(window.firstResponder is NSTextField), window.attachedSheet == nil,
                  let player, player.currentSong != nil else { return event }
            player.playOrPause()
            return nil
        }
    }
}

/// Hands the window a view is in to `found` once it's in one.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReaderView()
        view.found = found
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReaderView: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }
}
