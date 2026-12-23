import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Flutter `QueueView` (the iPhone's `QueuePage`) for the Mac's pane, full player and mini player, in the iPhone's
/// sections (N88, D364, Spotify's): the songs played dimmed, "Now Playing" with the playing one lit with its level
/// bars, "Next in Queue" (the user's queue, with its own Clear) only while it has songs, "Up Next" (the rest of
/// what's playing), Auto DJ's songs last under "Autoplay" (C21, D90). The Mac's own (D321: the queue\'s
/// remove and clear): shuffle, repeat and the ∞ button in the header, with **Clear** (everything after the current
/// song but Auto DJ's: "Next in Queue" and "Up Next"), a double-click plays a row, rows are dragged to reorder
/// (each section within itself, as the iPhone's), selected with Cmd- and Shift-click, and removed with the Delete
/// key or the right-click menu, which also has the song menu. Songs dragged in from a page go in where they're
/// dropped: into "Next in Queue" (or just under the playing song) they join the user's queue (M20).
struct QueueList: View {
    /// The window's song menu (its sheets live in the main window): the mini player's rows go without it.
    var hasSongMenu = true

    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @State private var selection = Set<UUID>()
    /// The list's height, to put "Now Playing" at the top when the queue opens or the song changes.
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            if player.queue.isEmpty {
                Text("No songs in queue")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Songs dropped on an empty queue play (M7).
                    .dropDestination(for: NavinxDrag.self) { drags, _ in
                        drop(drags, at: 0)
                    }
            } else {
                list
            }
        }
    }

    // MARK: The header

    /// Songs after the current one other than Auto DJ's ("Next in Queue" and "Up Next"): what the header's Clear
    /// takes.
    private var hasUpcoming: Bool {
        player.currentSong != nil && player.currentIndex + 1 < min(player.playQueue.autoplayStart, player.queue.count)
    }

    /// The header holds the controls; "Up Next", its title before N88, is now a section's heading (as the iPhone's).
    private var header: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 4)
            modeToggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) { player.toggleShuffle() }
            modeToggle(
                "Repeat",
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: player.repeatMode != .off
            ) { player.toggleRepeat() }
            modeToggle("Autoplay", systemImage: "infinity", isOn: player.isRefillOn, value: player.isRefillOn ? player.refillSource.label : "Off") {
                player.toggleRefill()
            }
            Button("Clear") {
                player.clearUpcoming()
                selection = []
            }
            .buttonStyle(.borderless)
            .disabled(!hasUpcoming)
            .help("Clear Next in Queue and Up Next")
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private func modeToggle(_ label: String, systemImage: String, isOn: Bool, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isOn ? Palette.accent : .secondary)
            .accessibilityValue(value ?? (isOn ? "On" : "Off"))
            .help(label)
    }

    // MARK: The list

    private var list: some View {
        let ids = player.playQueue.entryIDs
        let places = Array(zip(ids, player.queue).enumerated())
        let count = places.count
        let autoplayStart = min(player.playQueue.autoplayStart, count)
        // Before the current song: what has played (dimmed). With nothing current, everything is "Up Next".
        let current = min(max(player.currentIndex, -1), count - 1)
        let queued = player.playQueue.queuedRange.clamped(to: (current + 1)..<max(autoplayStart, current + 1))
        // The rest of what's playing (the source), before Auto DJ's songs.
        let sourceStart = max(queued.upperBound, current + 1)
        let sourceEnd = max(autoplayStart, sourceStart)
        return ScrollViewReader { proxy in
            List(selection: $selection) {
                if current > 0 {
                    Section {
                        rows(places[..<current], from: 0)
                    }
                }
                if current >= 0 {
                    Section {
                        // A drop just under the playing song starts (or tops) the user's queue.
                        rows(places[current...current], from: current) { offset in offset > 0 }
                            .moveDisabled(true)
                        // Gone back with Previous: what played after it comes before the queue (N88).
                        rows(places[(current + 1)..<queued.lowerBound], from: current + 1)
                    } header: {
                        heading("Now Playing")
                    }
                }
                if !queued.isEmpty {
                    Section {
                        rows(places[queued], from: queued.lowerBound) { _ in true }
                    } header: {
                        heading("Next in Queue") {
                            Button("Clear") {
                                player.clearQueued()
                                selection.formIntersection(player.playQueue.entryIDs)
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12, weight: .semibold))
                            .help("Clear Next in Queue")
                        }
                    }
                }
                Section {
                    rows(places[sourceStart..<sourceEnd], from: sourceStart)
                } header: {
                    heading("Up Next")
                }
                if autoplayStart < count {
                    Section {
                        rows(places[autoplayStart...], from: autoplayStart)
                    } header: {
                        heading("Autoplay")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: UUID.self) { picked in
                menu(for: picked)
            } primaryAction: { picked in
                if let id = picked.first, picked.count == 1, let index = ids.firstIndex(of: id) {
                    player.skip(toIndex: index)
                }
            }
            .onDeleteCommand { remove(selection) }
            // The Song menu's songs while the queue has the keyboard (M7).
            .focusedValue(\.songList, hasSongMenu ? SongListFocus(songs: selectedSongs) : nil)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            .onAppear { revealCurrent(proxy) }
            .onChange(of: player.currentIndex) { revealCurrent(proxy) }
            // Rows that have gone leave the selection.
            .onChange(of: ids) { _, ids in selection.formIntersection(ids) }
        }
    }

    /// A section's heading (the size the "Autoplay" heading had), with `accessory` at its end.
    private func heading(_ title: String, @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory()
        }
    }

    /// The rows from `start` on, reordered among themselves (each section within itself, as the iPhone's).
    /// `queuesDrop`: whether songs dropped at an offset among these rows join the user's queue.
    private func rows(
        _ places: ArraySlice<(offset: Int, element: (UUID, Song))>, from start: Int,
        queuesDrop: @escaping (Int) -> Bool = { _ in false }
    ) -> some View {
        let currentIndex = player.currentIndex
        return ForEach(Array(places), id: \.element.0) { index, pair in
            QueueRow(song: pair.1, isPlaying: index == currentIndex, isPast: index < currentIndex)
                .tag(pair.0)
                .listRowBackground(
                    index == currentIndex ? RoundedRectangle(cornerRadius: 8).fill(Palette.accent.opacity(0.12)) : nil
                )
        }
        .onMove { from, to in
            if let from = from.first { player.reorderQueue(from: start + from, to: start + to) }
        }
        // Songs, an album or a playlist dragged in from a page go in where they're dropped (M7).
        .dropDestination(for: NavinxDrag.self) { drags, offset in
            _ = drop(drags, at: start + offset, queued: queuesDrop(offset))
        }
    }

    @discardableResult
    private func drop(_ drags: [NavinxDrag], at index: Int, queued: Bool = false) -> Bool {
        let dropped = DragBoard.items(for: drags)
        guard !dropped.isEmpty else { return false }
        Task { await SongDrops.insert(dropped, at: index, queued: queued, player: player, account: account, toasts: toasts) }
        return true
    }

    private var selectedSongs: [Song] {
        indices(of: selection).compactMap { player.queue.indices.contains($0) ? player.queue[$0] : nil }
    }

    @ViewBuilder
    private func menu(for picked: Set<UUID>) -> some View {
        let indices = indices(of: picked)
        if hasSongMenu, indices.count == 1, let index = indices.first, player.queue.indices.contains(index) {
            SongMenuItems(song: player.queue[index])
        }
        if !indices.isEmpty {
            Section {
                Button(
                    indices.count == 1 ? "Remove from Queue" : "Remove \(indices.count) Songs from Queue",
                    systemImage: "minus.circle"
                ) {
                    remove(picked)
                }
            }
        }
    }

    private func indices(of ids: Set<UUID>) -> IndexSet {
        IndexSet(player.playQueue.entryIDs.enumerated().filter { ids.contains($0.element) }.map(\.offset))
    }

    private func remove(_ ids: Set<UUID>) {
        let doomed = indices(of: ids)
        guard !doomed.isEmpty else { return }
        player.dropFromQueue(at: doomed)
        selection.subtract(ids)
    }

    /// "Now Playing" at the top, as the iPhone's queue opens on it: the playing row just under its heading.
    private func revealCurrent(_ proxy: ScrollViewProxy) {
        let ids = player.playQueue.entryIDs
        guard ids.indices.contains(player.currentIndex) else { return }
        // A unit anchor puts the row's own point at the list's: the row's top lands at y * (list - row) points.
        let headingRoom: CGFloat = 32
        let rowHeight: CGFloat = 44
        let y = listHeight > rowHeight + headingRoom ? headingRoom / (listHeight - rowHeight) : 0
        proxy.scrollTo(ids[player.currentIndex], anchor: UnitPoint(x: 0.5, y: y))
    }
}

/// The iPhone's `QueueRow`: cover, title and artist; the playing one in the accent with its level bars, the songs
/// played dimmed.
private struct QueueRow: View {
    let song: Song
    let isPlaying: Bool
    let isPast: Bool

    // Optional: a list cell can be updated once more after its list left the window (M10, `SongTitleCell`).
    @Environment(PlayerModel.self) private var player: PlayerModel?

    var body: some View {
        HStack(spacing: 10) {
            AlbumArtwork(coverArt: song.coverArt, size: 36, cornerRadius: 5)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title)
                    .font(.system(size: 13, weight: isPlaying ? .bold : .regular))
                    .foregroundStyle(isPlaying ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Text(song.artist ?? "Unknown Artist")
                    .font(.system(size: 12))
                    .foregroundStyle(isPlaying ? AnyShapeStyle(Palette.accent.opacity(0.8)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isPlaying {
                LevelBars(color: Palette.accent, isPlaying: player?.isPlaying ?? false)
            }
        }
        .opacity(isPast ? 0.45 : 1)
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isPlaying ? "Playing" : (isPast ? "Played" : ""))
    }
}
