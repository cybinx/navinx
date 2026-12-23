import AppCore
import ImportKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Flutter `PlaylistScreen`: the page, its filter, its two editing modes and its Download button.
struct PlaylistView: View {
    let seed: Playlist

    private enum Mode { case normal, selecting, reordering }

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(LibraryModel.self) private var library
    @Environment(PinnedPlaylistsModel.self) private var favorites
    @Environment(PlaylistSheets.self) private var sheets
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The server's section for missing songs, when it offers one to this account (C117).
    @Environment(\.serverMissing) private var serverMissing
    @State private var playlist: Playlist?
    @State private var isLoading = true
    /// The first load failed for a reason other than the playlist being gone, and nothing earlier
    /// can stand in for it.
    @State private var loadFailed = false
    /// The songs shown came from the server on this visit. Removing and reordering go by place in the
    /// list, so they wait for it: against a copy saved earlier they could change the wrong song.
    @State private var isFromServer = false
    /// The server didn't answer the first load, so the page shows a copy saved earlier.
    @State private var showsSavedCopy = false
    /// Navidrome lets an administrator change any playlist; asked only for one that isn't the account's own.
    @State private var isAdmin = false
    @State private var showsFilter = false
    @State private var query = ""
    @State private var mode = Mode.normal
    @State private var selected: Set<Int> = []
    @State private var showsRemoveConfirmation = false
    /// The last write. Each waits for the one before, as they go by place in the list.
    @State private var lastWrite: Task<Void, Never>?
    /// Counts the failed writes: one made before a failure is dropped, as its place in the list was
    /// worked out against a list the server never got.
    @State private var failures = 0
    /// The writes not yet finished, the one being made among them.
    @State private var queued = 0
    /// A load came while writes were queued or on their way: it loads again once they're done, as an
    /// answer from before them would put back songs they removed and shift the places the next go by.
    @State private var reloadsAfterWrites = false
    /// The failures whose toast already says the writes behind them were dropped.
    @State private var announcedDrop = -1
    @State private var failureText = ""
    /// The phone's Missing Music list (C79): this playlist's songs not on the server yet, shown greyed
    /// among its songs. Never part of `playlist.songs`, so the places the writes go by stay the server's.
    @State private var missing = MissingMusicModel()
    /// The ⋯ menu's "Show Missing Songs" for this playlist.
    @State private var showsMissing = true
    /// The grey row being checked with the server.
    @State private var checkingEntry: UUID?
    /// Arrived songs on their way into the playlist: their grey rows are hidden meanwhile.
    @State private var addingEntries: Set<UUID> = []
    /// Another version of a grey row's song is on the server: asked before it is added.
    @State private var closeArrival: Arrival?
    /// The grey row whose song is being chosen on the server (C116).
    @State private var choosingFor: MissingEntry?
    /// Check Again for the whole playlist is on its way (C116).
    @State private var isCheckingAll = false
    /// Check Again's close matches, for a quick review (C116).
    @State private var reviewing: [Arrival] = []

    /// Another user's public playlist can be played and queued but not changed: the server would refuse.
    private var canEdit: Bool {
        DetailLogic.canEdit(playlist ?? seed, username: account.active?.username, isAdmin: isAdmin)
    }

    /// Removing and reordering songs: only on the server's own list.
    private var canEditSongs: Bool { canEdit && isFromServer }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .navigationTitle(seed.name)
            } else if let playlist {
                if mode == .reordering {
                    reorderPage(playlist)
                } else {
                    page(playlist)
                }
            } else if loadFailed {
                DetailMessage(icon: "exclamationmark.circle", text: "Error loading playlist") {
                    Task {
                        isLoading = true
                        await load()
                    }
                }
                .navigationTitle(seed.name)
            } else {
                Text("Playlist not found").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Play, Shuffle and a song tapped here are plays of this playlist (D385).
        .environment(\.playlistPlayedFrom, seed.id)
        .background(Palette.background)
        .toolbarTitleDisplayMode(mode == .reordering ? .inlineLarge : .inline)
        .navigationBarBackButtonHidden(mode == .reordering)
        // Again when the server comes back or goes (offline mode, or no connection on opening).
        .task(id: account.client != nil) { await load() }
        // N89: its first rows' heads fetched ahead for the own engine, after a second here.
        .preloadsHeads(of: playlist?.songs ?? [], from: .page)
        .task(id: account.active) {
            if !DetailLogic.canEdit(seed, username: account.active?.username, isAdmin: false) { isAdmin = await account.isAdmin() }
        }
        // Again on coming back to the page: Check Again may have changed the list.
        .onAppear(perform: loadMissing)
        .onChange(of: account.active?.accountKey.mark) { loadMissing() }
        // The list changed elsewhere: Check Again by itself may have added songs to this playlist (N84,
        // D352), which the page then loads from the server.
        .onReceive(NotificationCenter.default.publisher(for: MissingMusicModel.changed)) { notice in
            guard MissingMusicModel.isFor(notice, account: missing.account) else { return }
            missing.reload()
            if (notice.userInfo?["playlists"] as? [String])?.contains(seed.id) == true, isFromServer {
                Task { await load() }
            }
        }
        .alert("Add this version?", isPresented: Binding(get: { closeArrival != nil }, set: { if !$0 { closeArrival = nil } }), presenting: closeArrival) { arrival in
            Button("Not Now", role: .cancel) {}
            Button("Add") { Task { await insert(arrival) } }
        } message: { arrival in
            Text("On your server: " + [arrival.foundTitle, arrival.foundAlbum].compactMap { $0 }.joined(separator: " · "))
        }
        .sheet(item: $choosingFor) { entry in
            ServerSongPicker(entry: entry) { song in choose(song, for: entry) }
        }
        .sheet(isPresented: Binding(get: { !reviewing.isEmpty }, set: { if !$0 { reviewing = [] } })) {
            MissingReviewSheet(arrivals: $reviewing) { arrival in
                Task { await insert(arrival) }
            } onPick: { song, entry in
                choose(song, for: entry)
            }
        }
        .alert("Remove songs", isPresented: $showsRemoveConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { removeSelected() }
        } message: {
            Text("Remove \(selected.count) song(s) from \"\(playlist?.name ?? "")\"?")
        }
    }

    /// With no server, the copy saved with its download, else as it was last opened (Flutter: the
    /// saved copy, with songs only if it was opened before). A load that fails shows the copy last
    /// opened, or the one the page was opened with if it has its songs, else an error with Retry; a
    /// playlist the server says is gone shows "Playlist not found".
    private func load() async {
        // Not while writes are queued or on their way: once they're done (`write`).
        guard queued == 0 else {
            reloadsAfterWrites = true
            isLoading = false
            return
        }
        if let client = account.client {
            do {
                let fresh = try await client.playlist(id: seed.id)
                // A write made while this was on its way: this answer may be older than it.
                guard queued == 0 else {
                    reloadsAfterWrites = true
                    isLoading = false
                    return
                }
                playlist = fresh
                isFromServer = true
                #if DEBUG
                seedMissingIfAsked(fresh)
                #endif
                showsSavedCopy = false
                library.remember(fresh)
                downloads.refresh(collectionID: fresh.id, songs: fresh.songs ?? [])
                loadFailed = false
            } catch where playlist == nil && !DetailLogic.isMissing(error) {
                playlist = library.openedPlaylists[seed.id] ?? (seed.songs != nil ? seed : nil)
                showsSavedCopy = playlist != nil
                loadFailed = playlist == nil
            } catch {
                // A reload that fails keeps the playlist already shown; one that is gone has none.
            }
        } else {
            playlist = downloads.playlist(id: seed.id) ?? library.openedPlaylists[seed.id] ?? seed
            isFromServer = false
            showsSavedCopy = false
        }
        isLoading = false
    }

    private func page(_ playlist: Playlist) -> some View {
        let songs = playlist.songs ?? []
        let rows = missingRows(playlist)
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    let side: CGFloat = geometry.size.width < 380 ? 190 : 240
                    PlaylistArtwork(playlist: playlist, size: side, cornerRadius: 14, prominentShadow: true)
                        .overlay(alignment: .bottomTrailing) {
                            if downloads.allDownloaded(songs) { DownloadedCoverBadge(style: .playlist) }
                        }
                        .collapsingHeaderArt()
                        .padding(.top, 12)
                        .padding(.bottom, 16)
                    header(playlist, songs: songs, missingCount: MissingPlacement.shownCount(rows))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    // Offline mode has its banner; this is a first load that failed.
                    if showsSavedCopy {
                        Text("Couldn't load from your server. Showing the copy last opened.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                    }
                    Divider()
                    if songs.isEmpty && MissingPlacement.shownCount(rows) == 0 {
                        Text("No songs in this playlist")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.top, 40)
                    } else if mode == .selecting {
                        selectionRows(songs)
                    } else {
                        songRows(songs, missingRows: showsMissingRows ? rows : nil)
                    }
                }
            }
        }
        .toolbar { toolbar(playlist, songs: songs) }
    }

    private func header(_ playlist: Playlist, songs: [Song], missingCount: Int = 0) -> some View {
        VStack(spacing: 4) {
            Text(playlist.name)
                .font(.system(size: 20, weight: .semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
            // The songs and the length are the server's songs only; the missing ones quieter beside them.
            Text("\(CountText.songs(songs.count)) • \(playlist.formattedDuration)\(Text(MissingPlacement.countText(missingCount).map { " · \($0)" } ?? "").foregroundStyle(Palette.secondaryText.opacity(0.6)))")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
            // (One piece with the filter under it, which slides: D279 (4).)
            VStack(spacing: 0) {
                PlayShuffleRow(songs: songs)
                SlidingFilter(isShown: showsFilter && mode != .reordering, placeholder: "Filter songs...", text: $query)
            }
            .padding(.top, 16)
        }
    }

    // MARK: The rows

    /// Flutter's `Dismissible` rows: a swipe left removes the song straight away, with no question. With
    /// `missingRows`, the playlist's missing songs stand greyed among them (C79).
    @ViewBuilder
    private func songRows(_ songs: [Song], missingRows: [MissingPlacement.Row]?) -> some View {
        if let missingRows, MissingPlacement.shownCount(missingRows) > 0 {
            let ids = PlaylistEditing.rowIDs(songs)
            LazyVStack(spacing: 0) {
                ForEach(missingRows, id: \.self) { row in
                    switch row {
                    case .song(let index):
                        songRow(songs, index: index, id: ids[index])
                    case .missing(let entry):
                        MissingSongRow(entry: entry, isChecking: checkingEntry == entry.id || isCheckingAll) { check(entry) }
                            .modifier(SwipeToRemove(systemImage: "minus.circle", actionName: "Forget") { forget(entry) })
                            // C116: the server's search, to choose the song that stands in its place.
                            .modifier(QueueSwipe(isEnabled: true, systemImage: "magnifyingglass") { choosingFor = entry })
                            .accessibilityAction(named: "Choose from Server") { choosingFor = entry }
                            .contextMenu {
                                Button("Choose from Server\u{2026}", systemImage: "magnifyingglass") { choosingFor = entry }
                                // C117: the server's own section for missing songs, at this song's artist; only
                                // where the server offers it, named by the server's tab (D106, D298).
                                if let serverMissing {
                                    Button(serverMissing.showLabel, systemImage: serverMissing.tabSymbol) {
                                        serverMissing.open(entry.artist)
                                    }
                                }
                                Button("Forget", systemImage: "minus.circle", role: .destructive) { forget(entry) }
                            }
                    }
                }
            }
        } else {
            plainSongRows(songs)
        }
    }

    @ViewBuilder
    /// A tap plays the whole playlist from that song, filtered or not (C85).
    private func songRow(_ songs: [Song], index: Int, id: String) -> some View {
        let row = SongRow(song: songs[index], list: songs, index: index)
        if canEditSongs {
            row.modifier(SwipeToRemove(systemImage: "trash") { remove(at: index) })
                .id(id)
        } else {
            row.id(id)
        }
    }

    private func plainSongRows(_ songs: [Song]) -> some View {
        let indexes = DetailLogic.filteredIndexes(songs, query: query)
        let ids = PlaylistEditing.rowIDs(songs)
        return LazyVStack(spacing: 0) {
            ForEach(indexes, id: \.self) { index in
                songRow(songs, index: index, id: ids[index])
            }
        }
    }

    /// Flutter's `CheckboxListTile`s. As there, the filter doesn't apply in this mode, and the ✓ rows
    /// are removed together while a row's own trash removes just that one.
    private func selectionRows(_ songs: [Song]) -> some View {
        let ids = PlaylistEditing.rowIDs(songs)
        return LazyVStack(spacing: 0) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, _ in
                selectionRow(songs[index], index: index)
            }
        }
    }

    private func selectionRow(_ song: Song, index: Int) -> some View {
        let isSelected = selected.contains(index)
        return HStack(spacing: 16) {
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.system(size: 20))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            SongLines(song: song)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Remove from Playlist", systemImage: "trash") {
                selected = PlaylistEditing.selection(selected, afterRemoving: index)
                remove(at: index)
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 18))
            .foregroundStyle(.red)
            .buttonStyle(.plain)
            .frame(width: 44, height: 44)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(minHeight: 72)
        .contentShape(.rect)
        .onTapGesture {
            if isSelected { selected.remove(index) } else { selected.insert(index) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("playlistSelectRow")
    }

    // MARK: Reordering

    /// Flutter's reorder page: the header stays while the songs move under it. In landscape there's
    /// no room for both, so the songs get the screen.
    private func reorderPage(_ playlist: Playlist) -> some View {
        let songs = playlist.songs ?? []
        return VStack(spacing: 0) {
            if verticalSizeClass != .compact {
                VStack(spacing: 16) {
                    PlaylistArtwork(playlist: playlist, size: 150, cornerRadius: 12)
                    header(playlist, songs: songs)
                }
                .padding(16)
                Divider()
            }
            PlaylistReorderList(songs: songs, onMove: saveOrder)
        }
        .navigationTitle("Reorder songs")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close", systemImage: "xmark") { mode = .normal }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done reordering", systemImage: "checkmark") { mode = .normal }
            }
        }
    }

    // MARK: The toolbar

    /// Flutter's capsule of glyphs, but for one. As separate items, six don't fit beside the back button
    /// and iOS hides the last two in its own ⋯; a trailing item is squeezed to one button's size; and
    /// the principal item, which keeps its own size, takes no touches beyond its centred slot. So five
    /// are the principal item with their own glass, and Download is the trailing item, at the edge.
    @ToolbarContentBuilder
    private func toolbar(_ playlist: Playlist, songs: [Song]) -> some ToolbarContent {
        if mode == .selecting {
            ToolbarItemGroup(placement: .topBarTrailing) {
                let allSelected = selected.count == songs.count
                Button(allSelected ? "Deselect all" : "Select all", systemImage: allSelected ? "checkmark.square" : "square") {
                    selected = allSelected ? [] : Set(songs.indices)
                }
                Button("Remove selected", systemImage: "trash") { showsRemoveConfirmation = true }
                    .tint(selected.isEmpty ? nil : .red)
                    .disabled(selected.isEmpty)
                // Not in Flutter, whose only ways out are leaving the page or removing songs (D50).
                Button("Done selecting", systemImage: "checkmark") {
                    selected = []
                    mode = .normal
                }
            }
        } else {
            ToolbarItem(placement: .principal) {
                ToolbarCapsule {
                    pageButtons(playlist, songs: songs)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .sharedBackgroundVisibility(.hidden)
            if account.client != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    CollectionDownloadButton(target: .playlist(playlist))
                }
            }
        }
    }

    @ViewBuilder
    private func pageButtons(_ playlist: Playlist, songs: [Song]) -> some View {
        let isFavorite = favorites.isFavorite(playlist.id)
        CapsuleButton(title: "Search in playlist", icon: showsFilter ? "magnifyingglass.circle.fill" : "magnifyingglass") {
            showsFilter.toggle()
            if !showsFilter { query = "" }
        }
        Menu {
            Button("Add all to queue", systemImage: "text.badge.plus") {
                player.queueUpAll(songs, toasts: toasts)
            }
            BatchItems(source: .playlist(playlist))
            if hasMissingSongs(playlist), canEditSongs, showsMissing {
                Button("Check Again", systemImage: "arrow.clockwise") { checkAll() }
                    .disabled(isCheckingAll)
            }
            if hasMissingSongs(playlist) {
                Toggle("Show Missing Songs", systemImage: "music.note.list", isOn: Binding(
                    get: { showsMissing },
                    set: { on in
                        showsMissing = on
                        if let mark = account.active?.accountKey.mark { MissingRowsSwitch().set(on, account: mark, playlistID: playlist.id) }
                    }
                ))
            }
            if canEdit {
                Button("Rename Playlist", systemImage: "pencil") {
                    sheets.renaming = PlaylistEdit(playlist: playlist) { name in
                        self.playlist?.name = name
                    }
                }
                Button("Delete Playlist", systemImage: "trash", role: .destructive) {
                    sheets.deleting = PlaylistEdit(playlist: playlist) { _ in dismiss() }
                }
            }
        } label: {
            CapsuleGlyph(title: "More options", icon: "ellipsis")
        }
        .buttonStyle(.plain)
        CapsuleButton(
            title: isFavorite ? "Remove from Favorites" : "Add to Favorites",
            icon: isFavorite ? "heart.fill" : "heart",
            color: isFavorite ? .red : .primary
        ) {
            favorites.toggle(playlist.id)
            toasts.show(favorites.isFavorite(playlist.id) ? "Added to favorites" : "Removed from favorites")
        }
        if canEditSongs {
            CapsuleButton(title: "Reorder songs", icon: "arrow.up.arrow.down", color: songs.count <= 1 ? .secondary : .primary) {
                mode = .reordering
            }
            .disabled(songs.count <= 1)
            CapsuleButton(title: "Select songs", icon: "checkmark.circle") {
                selected = []
                mode = .selecting
            }
        }
    }

    // MARK: Missing songs (C79)

    private func loadMissing() {
        let mark = account.active?.accountKey.mark
        missing.load(account: mark)
        showsMissing = mark.map { MissingRowsSwitch().isOn(account: $0, playlistID: seed.id) } ?? true
    }

    /// This playlist's groups on the Missing Music list, without the songs on their way in.
    private func missingGroups(_ playlist: Playlist) -> [MissingGroup] {
        MissingPlacement.groups(in: missing.list, playlistID: playlist.id).map { group in
            var group = group
            group.entries.removeAll { addingEntries.contains($0.id) }
            return group
        }
    }

    /// The rows with the missing songs among them, whatever the mode (the header counts them); empty when
    /// switched off, offline, or not the server's own list.
    private func missingRows(_ playlist: Playlist) -> [MissingPlacement.Row] {
        guard showsMissing, account.client != nil, isFromServer else { return [] }
        let groups = missingGroups(playlist)
        guard !groups.isEmpty else { return [] }
        return MissingPlacement.rows(songIDs: (playlist.songs ?? []).map(\.id), groups: groups)
    }

    /// Shown among the songs: the normal mode only, with no filter typed.
    private var showsMissingRows: Bool {
        MissingPlacement.shows(
            isNormalMode: mode == .normal,
            isFiltering: !query.trimmingCharacters(in: .whitespaces).isEmpty,
            isOnline: account.client != nil && isFromServer,
            isSwitchedOn: showsMissing
        )
    }

    /// The ⋯ menu's switch shows only when there's something it could show.
    private func hasMissingSongs(_ playlist: Playlist) -> Bool {
        missingGroups(playlist).contains { group in group.entries.contains { $0.anchor != nil } }
    }

    /// A grey row's tap: is it on the server now? Sure: added in place; another version: asked first.
    private func check(_ entry: MissingEntry) {
        guard checkingEntry == nil, let client = account.client,
              let group = missing.list.groups.first(where: { $0.entries.contains { $0.id == entry.id } }) else { return }
        checkingEntry = entry.id
        Task {
            let answer = await MissingAdding.check(entry, in: group, search: ImportServerLink(client: client))
            checkingEntry = nil
            switch answer {
            case .arrived(let arrival): await insert(arrival)
            case .close(let arrival): closeArrival = arrival
            case .notYet: toasts.show("Not on your server yet.")
            case .notChecked: toasts.show("Couldn't be checked with your server.")
            }
        }
    }

    /// The arrived song into the playlist at the grey row's place, through the page's own queue of
    /// writes; it leaves the Missing Music list once the server has it.
    /// `isPicked`: the user picked the song themselves, so it goes in whatever stands there.
    private func insert(_ arrival: Arrival, isPicked: Bool = false) async {
        guard let client = account.client, isFromServer else { return }
        let song: Song
        do {
            song = try await client.song(id: arrival.foundID)
        } catch {
            toasts.show("Error adding song: \(error.localizedDescription)")
            return
        }
        // As the page is now, after the wait.
        guard let playlist, let group = missing.list.groups.first(where: { $0.id == arrival.group }),
              group.entries.contains(where: { $0.id == arrival.entry.id }),
              // Tapped twice, or Check Again has it: its write is on its way.
              !addingEntries.contains(arrival.entry.id) else { return }
        let songs = playlist.songs ?? []
        // Already at its place (another device with the same list, N109): only the grey row goes. Not while a
        // write is on its way: the page then shows songs the server may still refuse.
        if !isPicked, queued == 0, MissingAdding.isThere(arrival, group: group, in: songs.map(\.id)) {
            withAnimation { missing.update { $0.added(arrival) } }
            toasts.show("\"\(song.title)\" is already in \(playlist.name)", checkmark: true)
            return
        }
        let placed = MissingAdding.placed(arrival, group: group, into: songs.map(\.id))
        var withSong = songs
        withSong.insert(song, at: placed.index)
        let entryID = arrival.entry.id
        addingEntries.insert(entryID)
        withAnimation { self.playlist = PlaylistEditing.updated(playlist, songs: withSong) }
        let ids = placed.songIDs
        write(before: playlist, success: "Added \"\(song.title)\" to \(playlist.name)", failure: "Error adding song") { client in
            // Check Again by itself waits for this write (N84).
            MissingMusicModel.writesUnderWay += 1
            defer { MissingMusicModel.writesUnderWay -= 1 }
            // A failure lets go of the entry once the page is back as the server has it (`send`).
            try await MissingAdding.add(playlistID: playlist.id, songIDs: ids, writer: ImportServerLink(client: client))
            missing.update { $0.added(arrival) }
            addingEntries.remove(entryID)
        }
    }

    /// "Choose from Server…" (C116): the picked song stands in the grey row's place, and the remembered
    /// one leaves the Missing Music list.
    private func choose(_ song: Song, for entry: MissingEntry) {
        guard let group = missing.list.groups.first(where: { $0.entries.contains { $0.id == entry.id } }) else { return }
        let arrival = MissingAdding.chosen(songID: song.id, title: song.title, album: song.album, for: entry, in: group)
        Task { await insert(arrival, isPicked: true) }
    }

    /// Check Again for the whole playlist (C116), with the same rules as a grey row's tap: the sure ones go
    /// in at once, in their places, in one write; the close ones are gathered for a quick review; a short
    /// result says what happened.
    private func checkAll() {
        guard !isCheckingAll, let client = account.client, let playlist, isFromServer else { return }
        let groups = missingGroups(playlist)
        let total = groups.reduce(0) { $0 + $1.missing.count }
        guard total > 0 else { return }
        isCheckingAll = true
        Task {
            await library.loadLibraryIfNeeded()
            let index = await ImportCatalog.index(songs: library.allSongs, albums: library.allAlbums, artists: library.artists)
            let found = await MissingAdding.arrivals(of: MissingList(groups: groups), savedLibrary: index, search: ImportServerLink(client: client))
            isCheckingAll = false
            let sure = found.arrivals.filter { !$0.isClose }
            let close = found.arrivals.filter(\.isClose)
            let unchecked = groups.flatMap(\.missing).filter { found.report.songs[$0.asSong] == .missing(.notChecked) }.count
            if found.arrivals.isEmpty, unchecked > 0 {
                toasts.show("Couldn't be checked with your server.")
                return
            }
            let settled = sure.isEmpty ? nil : insertAll(sure)
            let there = settled?.alreadyThere.count ?? 0
            toasts.show(MissingAdding.summary(added: settled?.added.count ?? 0, alreadyThere: there, toReview: close.count, stillMissing: total - found.arrivals.count))
            if !close.isEmpty { reviewing = close }
        }
    }

    /// Every sure arrival into the playlist at its grey row's place, in one write through the page's queue;
    /// they leave the Missing Music list once the server has them, and the page loads the songs after.
    /// The ones already at their place (N109) only leave the list; with nothing else, nothing is written.
    private func insertAll(_ arrivals: [Arrival]) -> MissingPlacement.Settled? {
        guard let playlist, isFromServer else { return nil }
        // Not the ones a tap is adding already.
        let arrivals = arrivals.filter { !addingEntries.contains($0.entry.id) }
        let groups = MissingPlacement.groups(in: missing.list, playlistID: playlist.id)
        let settled = MissingAdding.settledAll(arrivals, groups: groups, into: (playlist.songs ?? []).map(\.id), trustsSongs: queued == 0)
        func takeOff() {
            missing.update { list in
                for arrival in arrivals.sorted(by: { $0.entry.position < $1.entry.position }) { list.added(arrival) }
            }
        }
        guard !settled.added.isEmpty else {
            withAnimation { takeOff() }
            return settled
        }
        let ids = settled.songIDs
        let entryIDs = Set(arrivals.map(\.entry.id))
        addingEntries.formUnion(entryIDs)
        write(before: playlist, success: nil, failure: "Error adding song") { client in
            MissingMusicModel.writesUnderWay += 1
            defer { MissingMusicModel.writesUnderWay -= 1 }
            try await MissingAdding.add(playlistID: playlist.id, songIDs: ids, writer: ImportServerLink(client: client))
            takeOff()
            addingEntries.subtract(entryIDs)
            // The new songs come from the server once the writes are done.
            reloadsAfterWrites = true
        }
        return settled
    }

    /// The swipe's Forget: off the Missing Music list (as its Remove), nothing on the server changes.
    private func forget(_ entry: MissingEntry) {
        missing.update { $0.remove(entry: entry.id) }
    }

    #if DEBUG
    /// `-UITestMissingSongs "<title>|<artist>|<album>"`: a made-up Missing Music list for the playlist
    /// opened, if it has none (a look at the grey rows without an import). Four made-up songs around its
    /// first three, and the given one, a song the server has, after its second.
    private func seedMissingIfAsked(_ playlist: Playlist) {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-UITestMissingSongs"), at + 1 < arguments.count,
              account.active?.accountKey.mark != nil else { return }
        let songs = (playlist.songs ?? []).map(\.id)
        guard songs.count >= 3 else { return }
        missing.load(account: account.active?.accountKey.mark)
        guard MissingPlacement.groups(in: missing.list, playlistID: playlist.id).isEmpty else { return }
        let given = arguments[at + 1].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let made = "Made-Up Artist"
        let group = MissingGroup(kind: .playlist, name: playlist.name, source: .spotifyDataDownload, waits: false, playlistID: playlist.id, entries: [
            MissingEntry(title: "Made-Up First", artist: made, position: 0, anchor: .start),
            MissingEntry(title: "Made-Up Second", artist: made, position: 2, anchor: .after(songs[0])),
            MissingEntry(title: "Made-Up Third", artist: made, position: 3, anchor: .after(songs[0])),
            MissingEntry(title: given.first ?? "", artist: given.count > 1 ? given[1] : "", album: given.count > 2 ? given[2] : nil, position: 5, anchor: .after(songs[1])),
            MissingEntry(title: "Made-Up Late", artist: made, position: 7, anchor: .after(songs[2])),
        ])
        missing.add([group])
    }
    #endif

    // MARK: Writing to the server

    private func remove(at index: Int) {
        guard let playlist, isFromServer else { return }
        let songs = PlaylistEditing.removing([index], from: playlist.songs ?? [])
        withAnimation { self.playlist = PlaylistEditing.updated(playlist, songs: songs) }
        write(before: playlist, success: "Song removed from playlist", failure: "Error removing song") { client in
            try await client.updatePlaylist(id: playlist.id, songIndexesToRemove: [index])
        }
    }

    private func removeSelected() {
        guard let playlist, isFromServer else { return }
        let indexes = selected
        let songs = PlaylistEditing.removing(indexes, from: playlist.songs ?? [])
        self.playlist = PlaylistEditing.updated(playlist, songs: songs)
        selected = []
        mode = .normal
        write(before: playlist, success: "Removed \(indexes.count) song(s) from playlist", failure: "Error removing song") { client in
            try await client.updatePlaylist(id: playlist.id, songIndexesToRemove: indexes.sorted(by: >))
        }
    }

    /// The whole order, after each drop (D46). Flutter's remove and add-at-the-end puts the song last.
    private func saveOrder(_ songs: [Song]) {
        guard let playlist, isFromServer else { return }
        self.playlist = PlaylistEditing.updated(playlist, songs: songs)
        let ids = songs.map(\.id)
        write(before: playlist, success: nil, failure: "Error reordering song") { client in
            try await client.setPlaylistSongs(id: playlist.id, songIDs: ids)
        }
    }

    /// The change shows at once. On failure the message shows and the page goes back to the server's
    /// list, or to `before` (the page as it was) when the server can't be reached. The writes queued
    /// behind a failed one are dropped.
    private func write(
        before: Playlist,
        success: String?,
        failure: String,
        _ operation: @escaping (SubsonicClient) async throws -> Void
    ) {
        let previous = lastWrite
        let id = seed.id
        let generation = failures
        queued += 1
        lastWrite = Task {
            await previous?.value
            await send(generation: generation, id: id, before: before, success: success, failure: failure, operation)
            queued -= 1
            // A load held back while the writes went: now, from what the server has after them.
            if queued == 0, reloadsAfterWrites {
                reloadsAfterWrites = false
                await load()
            }
        }
    }

    private func send(
        generation: Int,
        id: String,
        before: Playlist,
        success: String?,
        failure: String,
        _ operation: @escaping (SubsonicClient) async throws -> Void
    ) async {
        guard generation == failures else {
            // Dropped. Said once, unless the failure's own message already did.
            if announcedDrop != generation {
                announcedDrop = generation
                toasts.show("\(failureText)\nYour other changes to this playlist were not saved.")
            }
            return
        }
        do {
            guard let client = account.client else { throw SubsonicError.network }
            try await operation(client)
            if let success { toasts.show(success) }
            // The Library's song counts, and Home's rows.
            await library.refreshPlaylists()
        } catch {
            failureText = "\(failure): \(error.localizedDescription)"
            // The writes behind this one are dropped below; the one message says so.
            if queued > 1 {
                announcedDrop = generation
                toasts.show("\(failureText)\nYour other changes to this playlist were not saved.")
            } else {
                toasts.show(failureText)
            }
            playlist = (try? await account.client?.playlist(id: id)) ?? before
            // After the restore, so a write made meanwhile is dropped too.
            failures += 1
            // The writes behind this one are dropped too: their grey rows come back.
            addingEntries = []
        }
    }
}

/// The page's toolbar: glyphs side by side on one glass capsule, the height of the back button.
private struct ToolbarCapsule<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .padding(.horizontal, 4)
            .appGlass(in: .capsule)
    }
}

private struct CapsuleGlyph: View {
    static let width: CGFloat = 42

    let title: String
    let icon: String
    var color: Color = .primary

    var body: some View {
        Label(title, systemImage: icon)
            .labelStyle(.iconOnly)
            .font(.system(size: 17))
            .foregroundStyle(color)
            .frame(width: Self.width, height: 44)
            .contentShape(.rect)
    }
}

private struct CapsuleButton: View {
    let title: String
    let icon: String
    var color: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CapsuleGlyph(title: title, icon: icon, color: color)
        }
        .buttonStyle(.plain)
    }
}

/// A song's title and artist, for the rows that have no cover: Flutter's plain `ListTile` text.
private struct SongLines: View {
    let song: Song

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(song.title)
                .font(.system(size: 16))
                .lineLimit(1)
            Text(song.artist ?? "")
                .font(.system(size: 14))
                .lineLimit(1)
        }
    }
}

/// The reorder page's rows, a `List` in edit mode for the system's handles. Each row has its own ID,
/// as a playlist can hold a song twice.
private struct PlaylistReorderList: View {
    private struct Entry: Identifiable {
        let id = UUID()
        let song: Song
    }

    let songs: [Song]
    let onMove: ([Song]) -> Void
    @State private var entries: [Entry]

    init(songs: [Song], onMove: @escaping ([Song]) -> Void) {
        self.songs = songs
        self.onMove = onMove
        _entries = State(initialValue: songs.map { Entry(song: $0) })
    }

    var body: some View {
        List {
            ForEach(entries) { entry in
                SongLines(song: entry.song)
                    .frame(minHeight: 72)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("playlistReorderRow")
            }
            .onMove { from, to in
                entries.move(fromOffsets: from, toOffset: to)
                onMove(entries.map(\.song))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .accessibilityIdentifier("playlistReorderList")
        // A failed reorder puts the old order back; a drop's own save leaves the same IDs.
        .onChange(of: songs.map(\.id)) { _, ids in
            if ids != entries.map(\.song.id) { entries = songs.map { Entry(song: $0) } }
        }
    }
}

/// A playlist's song that isn't on the server yet (C79): greyed, text only, no cover, as an offline
/// song that isn't downloaded. A tap checks the server for it; a swipe left forgets it.
struct MissingSongRow: View {
    let entry: MissingEntry
    let isChecking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(light: 0xE0E0E0, dark: 0x2A2A2A))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 15, weight: .medium))
                        .lineLimit(1)
                    if !entry.artist.isEmpty {
                        Text(entry.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(.gray)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isChecking { ProgressView() }
            }
            .padding(.horizontal, 16)
            .frame(height: 68)
            .contentShape(.rect)
            .opacity(0.4)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.title, entry.artist, "not on your server"].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint("Checks your server")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("playlistMissingRow")
    }
}
