import AppCore
import ImportKit
import PlaybackKit
import SubsonicKit
import SwiftUI

extension EnvironmentValues {
    /// Leaves the page shown (a deleted playlist): back one page, or Home for a sidebar item.
    @Entry var closePage: () -> Void = {}
}

/// The playlist page (the iPhone's `PlaylistView`), with the Mac's list in place of its two editing modes:
/// songs are reordered by dragging them in the list, selected with Cmd- and Shift-click, and removed with the
/// Delete key (after the iPhone's question) or the right-click menu. The missing songs (C79) stand greyed among
/// them with their actions; the toolbar holds the filter, More (Add all to queue, the batch actions, Check
/// Again, Show Missing Songs, Rename, Delete), Favorites and the download button.
struct PlaylistPage: View {
    let seed: Playlist

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(LibraryModel.self) private var library
    @Environment(PinnedPlaylistsModel.self) private var favorites
    @Environment(PlaylistSheets.self) private var sheets
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.closePage) private var closePage
    @Environment(\.serverMissing) private var serverMissing
    @State private var playlist: Playlist?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var isFromServer = false
    @State private var showsSavedCopy = false
    @State private var isAdmin = false
    @State private var showsFilter = false
    @State private var query = ""
    @State private var selection: Set<SongListID> = []
    /// The songs the Delete key or the menu asked to remove, waiting for the question's answer.
    @State private var removing: Set<Int> = []
    @State private var lastWrite: Task<Void, Never>?
    @State private var failures = 0
    @State private var queued = 0
    @State private var reloadsAfterWrites = false
    @State private var announcedDrop = -1
    @State private var failureText = ""
    @State private var missing = MissingMusicModel()
    @State private var showsMissing = true
    @State private var checkingEntry: UUID?
    @State private var addingEntries: Set<UUID> = []
    @State private var closeArrival: Arrival?
    @State private var choosingFor: MissingEntry?
    @State private var isCheckingAll = false
    @State private var reviewing: [Arrival] = []

    private var canEdit: Bool {
        DetailLogic.canEdit(playlist ?? seed, username: account.active?.username, isAdmin: isAdmin)
    }

    /// Removing and reordering: only on the server's own list (writes go by place in it).
    private var canEditSongs: Bool { canEdit && isFromServer }

    var body: some View {
        // A stack, not a Group: a Group gives its modifiers to each child, so the load ran again when the page came.
        ZStack {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let playlist {
                page(playlist)
            } else if loadFailed {
                DetailMessage(icon: "exclamationmark.circle", text: "Error loading playlist") {
                    Task {
                        isLoading = true
                        await load()
                    }
                }
            } else {
                Text("Playlist not found").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Play, Shuffle and a song played here are plays of this playlist (D385).
        .environment(\.playlistPlayedFrom, seed.id)
        .pageBackground()
        .navigationTitle(playlist?.name ?? seed.name)
        .task(id: account.client != nil) { await load() }
        // N89: its first rows' heads fetched ahead for the own engine, after a second here.
        .preloadsHeads(of: playlist?.songs ?? [], from: .page)
        .task(id: account.active) {
            if !DetailLogic.canEdit(seed, username: account.active?.username, isAdmin: false) { isAdmin = await account.isAdmin() }
        }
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
        #if DEBUG
        .onChange(of: PageCheckRequest.shared.serial) {
            switch PageCheckRequest.shared.request {
            case .move(let from, let to)?: saveOrder(moving: IndexSet(integer: from), to: to)
            case .remove(let index)?:
                removing = [index]
                removeAsked()
            case nil: break
            }
        }
        #endif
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
        .alert("Remove songs", isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } })) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { removeAsked() }
        } message: {
            Text("Remove \(removing.count) song(s) from \"\(playlist?.name ?? "")\"?")
        }
    }

    /// As the iPhone's: the server's list; a failed first load shows the copy last opened (or an error with
    /// Retry); with no server, the copy saved with its download or opening.
    private func load() async {
        guard queued == 0 else {
            reloadsAfterWrites = true
            isLoading = false
            return
        }
        if let client = account.client {
            do {
                let fresh = try await client.playlist(id: seed.id)
                guard queued == 0 else {
                    reloadsAfterWrites = true
                    isLoading = false
                    return
                }
                playlist = fresh
                isFromServer = true
                showsSavedCopy = false
                library.remember(fresh)
                downloads.refresh(collectionID: fresh.id, songs: fresh.songs ?? [])
                loadFailed = false
            } catch where playlist == nil && !DetailLogic.isMissing(error) {
                playlist = library.openedPlaylists[seed.id] ?? (seed.songs != nil ? seed : nil)
                showsSavedCopy = playlist != nil
                loadFailed = playlist == nil
            } catch {
            }
        } else {
            playlist = downloads.playlist(id: seed.id) ?? library.openedPlaylists[seed.id] ?? seed
            isFromServer = false
            showsSavedCopy = false
        }
        isLoading = false
        pageNote("playlist songs=\(playlist?.songs?.count ?? -1) from server=\(isFromServer) can edit=\(canEditSongs)")
    }

    // MARK: The page

    private func page(_ playlist: Playlist) -> some View {
        let songs = playlist.songs ?? []
        let rows = missingRows(playlist)
        let showsGrey = showsMissingRows && MissingPlacement.shownCount(rows) > 0
        let isFiltering = !query.trimmingCharacters(in: .whitespaces).isEmpty
        return List(selection: $selection) {
            header(playlist, songs: songs, missingCount: MissingPlacement.shownCount(rows))
                .songListHeaderRow()
            if songs.isEmpty && MissingPlacement.shownCount(rows) == 0 {
                Text("No songs in this playlist")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .songListHeaderRow()
            } else {
                SongListColumnTitles(columns: .mixed)
                    .songListHeaderRow()
                    .padding(.horizontal, 8)
                if showsGrey {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        switch row {
                        case .song(let index):
                            SongListRow(song: songs[index], columns: .mixed).tag(SongListID.song(index))
                        case .missing(let entry):
                            MissingSongRow(entry: entry, isChecking: checkingEntry == entry.id || isCheckingAll)
                                .tag(SongListID.missing(entry.id))
                        }
                    }
                    .onMove(perform: canEditSongs ? { moveRows(rows, from: $0, to: $1) } : nil)
                } else {
                    // A double-click plays the whole playlist from that song, filtered or not (C85).
                    ForEach(DetailLogic.filteredIndexes(songs, query: query), id: \.self) { index in
                        SongListRow(song: songs[index], columns: .mixed).tag(SongListID.song(index))
                    }
                    .onMove(perform: canEditSongs && !isFiltering ? { saveOrder(moving: $0, to: $1) } : nil)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .songListActions(
            songs: songs,
            selection: $selection,
            // A playlist that can be reordered keeps the rows' drag for that (D327).
            dragsSongs: !canEditSongs,
            onDelete: canEditSongs ? { askToRemove($0) } : nil,
            onOpenMissing: { id in if let entry = entry(id, rows: rows) { check(entry) } }
        ) { ids in
            rowItems(ids, rows: rows)
        }
        .toolbar { toolbar(playlist, songs: songs) }
    }

    private func header(_ playlist: Playlist, songs: [Song], missingCount: Int) -> some View {
        HStack(alignment: .bottom, spacing: 24) {
            PlaylistArtwork(playlist: playlist, size: 220, cornerRadius: 10, prominentShadow: true)
                .overlay(alignment: .bottomTrailing) {
                    if downloads.allDownloaded(songs) { DownloadedCoverBadge(style: .playlist) }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(playlist.name)
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text("\(CountText.songs(songs.count)) • \(playlist.formattedDuration)\(Text(MissingPlacement.countText(missingCount).map { " · \($0)" } ?? "").foregroundStyle(Palette.secondaryText.opacity(0.6)))")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                if showsSavedCopy {
                    Text("Couldn't load from your server. Showing the copy last opened.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                }
                PlayShuffleRow(songs: songs)
                    .padding(.top, 10)
                if showsFilter {
                    SongFilterField(placeholder: "Filter songs...", text: $query)
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    /// The page's items in the right-click menu: Remove for the songs (with edit rights); for one grey row, its
    /// own actions (the iPhone's long press and swipes).
    @ViewBuilder
    private func rowItems(_ ids: Set<SongListID>, rows: [MissingPlacement.Row]) -> some View {
        let indexes = Set(ids.compactMap(\.index))
        if canEditSongs, !indexes.isEmpty {
            Section {
                Button(indexes.count == 1 ? "Remove from Playlist" : "Remove \(indexes.count) Songs from Playlist", systemImage: "trash") {
                    removing = indexes
                }
            }
        }
        if ids.count == 1, case .missing(let id)? = ids.first, let entry = entry(id, rows: rows) {
            Button("Choose from Server\u{2026}", systemImage: "magnifyingglass") { choosingFor = entry }
            if let serverMissing {
                Button(serverMissing.showLabel, systemImage: serverMissing.tabSymbol) {
                    serverMissing.open(entry.artist)
                }
            }
            Button("Forget", systemImage: "minus.circle", role: .destructive) { forget(entry) }
        }
    }

    private func entry(_ id: UUID, rows: [MissingPlacement.Row]) -> MissingEntry? {
        for row in rows {
            if case .missing(let entry) = row, entry.id == id { return entry }
        }
        return nil
    }

    @ToolbarContentBuilder
    private func toolbar(_ playlist: Playlist, songs: [Song]) -> some ToolbarContent {
        let isFavorite = favorites.isFavorite(playlist.id)
        ToolbarItemGroup {
            Button("Search in playlist", systemImage: showsFilter ? "magnifyingglass.circle.fill" : "magnifyingglass") {
                showsFilter.toggle()
                if !showsFilter { query = "" }
            }
            .help("Search in playlist")
            Menu("More options", systemImage: "ellipsis.circle") {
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
                        sheets.deleting = PlaylistEdit(playlist: playlist) { _ in closePage() }
                    }
                }
            }
            .help("More options")
            Button(isFavorite ? "Remove from Favorites" : "Add to Favorites", systemImage: isFavorite ? "heart.fill" : "heart") {
                favorites.toggle(playlist.id)
                toasts.show(favorites.isFavorite(playlist.id) ? "Added to favorites" : "Removed from favorites")
            }
            .foregroundStyle(isFavorite ? Color.red : .primary)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            if account.client != nil {
                CollectionDownloadButton(target: .playlist(playlist))
            }
        }
    }

    // MARK: Missing songs (C79)

    private func loadMissing() {
        let mark = account.active?.accountKey.mark
        missing.load(account: mark)
        showsMissing = mark.map { MissingRowsSwitch().isOn(account: $0, playlistID: seed.id) } ?? true
    }

    private func missingGroups(_ playlist: Playlist) -> [MissingGroup] {
        MissingPlacement.groups(in: missing.list, playlistID: playlist.id).map { group in
            var group = group
            group.entries.removeAll { addingEntries.contains($0.id) }
            return group
        }
    }

    private func missingRows(_ playlist: Playlist) -> [MissingPlacement.Row] {
        guard showsMissing, account.client != nil, isFromServer else { return [] }
        let groups = missingGroups(playlist)
        guard !groups.isEmpty else { return [] }
        return MissingPlacement.rows(songIDs: (playlist.songs ?? []).map(\.id), groups: groups)
    }

    /// Shown among the songs with no filter typed (the Mac has no other modes).
    private var showsMissingRows: Bool {
        MissingPlacement.shows(
            isNormalMode: true,
            isFiltering: !query.trimmingCharacters(in: .whitespaces).isEmpty,
            isOnline: account.client != nil && isFromServer,
            isSwitchedOn: showsMissing
        )
    }

    private func hasMissingSongs(_ playlist: Playlist) -> Bool {
        missingGroups(playlist).contains { group in group.entries.contains { $0.anchor != nil } }
    }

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

    /// `isPicked`: the person picked the song themselves, so it goes in whatever stands there.
    private func insert(_ arrival: Arrival, isPicked: Bool = false) async {
        guard let client = account.client, isFromServer else { return }
        let song: Song
        do {
            song = try await client.song(id: arrival.foundID)
        } catch {
            toasts.show("Error adding song: \(error.localizedDescription)")
            return
        }
        guard let playlist, let group = missing.list.groups.first(where: { $0.id == arrival.group }),
              group.entries.contains(where: { $0.id == arrival.entry.id }),
              // Clicked twice, or Check Again has it: its write is on its way.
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

    private func choose(_ song: Song, for entry: MissingEntry) {
        guard let group = missing.list.groups.first(where: { $0.entries.contains { $0.id == entry.id } }) else { return }
        let arrival = MissingAdding.chosen(songID: song.id, title: song.title, album: song.album, for: entry, in: group)
        Task { await insert(arrival, isPicked: true) }
    }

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

    /// The ones already at their place (N109) only leave the list; with nothing else, nothing is written.
    private func insertAll(_ arrivals: [Arrival]) -> MissingPlacement.Settled? {
        guard let playlist, isFromServer else { return nil }
        // Not the ones a click is adding already.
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
            reloadsAfterWrites = true
        }
        return settled
    }

    private func forget(_ entry: MissingEntry) {
        missing.update { $0.remove(entry: entry.id) }
    }

    // MARK: Writing to the server

    /// The Delete key: the selected songs, after the iPhone's question (its Select mode's).
    private func askToRemove(_ ids: Set<SongListID>) {
        let indexes = Set(ids.compactMap(\.index))
        guard canEditSongs, !indexes.isEmpty else { return }
        removing = indexes
    }

    private func removeAsked() {
        guard let playlist, isFromServer, !removing.isEmpty else { return }
        let indexes = removing
        removing = []
        selection = []
        let songs = PlaylistEditing.removing(indexes, from: playlist.songs ?? [])
        withAnimation { self.playlist = PlaylistEditing.updated(playlist, songs: songs) }
        let success = indexes.count == 1 ? "Song removed from playlist" : "Removed \(indexes.count) song(s) from playlist"
        write(before: playlist, success: success, failure: "Error removing song") { client in
            try await client.updatePlaylist(id: playlist.id, songIndexesToRemove: indexes.sorted(by: >))
        }
    }

    /// A drag in the song list (no grey rows shown): the whole order after each drop (D46).
    private func saveOrder(moving offsets: IndexSet, to destination: Int) {
        guard let playlist else { return }
        var songs = playlist.songs ?? []
        songs.move(fromOffsets: offsets, toOffset: destination)
        saveOrder(songs)
    }

    /// A drag with grey rows among the songs: only songs move, to the place among the songs the drop is at
    /// (the grey rows follow the songs they stand after).
    private func moveRows(_ rows: [MissingPlacement.Row], from offsets: IndexSet, to destination: Int) {
        guard let playlist else { return }
        var sources = IndexSet()
        for offset in offsets {
            guard case .song(let index) = rows[offset] else { return }
            sources.insert(index)
        }
        let target = rows[..<min(destination, rows.count)].filter { if case .song = $0 { true } else { false } }.count
        var songs = playlist.songs ?? []
        songs.move(fromOffsets: sources, toOffset: target)
        saveOrder(songs)
    }

    private func saveOrder(_ songs: [Song]) {
        guard let playlist, isFromServer, songs.map(\.id) != (playlist.songs ?? []).map(\.id) else { return }
        selection = []
        self.playlist = PlaylistEditing.updated(playlist, songs: songs)
        let ids = songs.map(\.id)
        write(before: playlist, success: nil, failure: "Error reordering song") { client in
            try await client.setPlaylistSongs(id: playlist.id, songIDs: ids)
        }
    }

    /// The change shows at once; on failure the message shows and the page goes back to the server's list (or
    /// to `before`); writes queued behind a failed one are dropped (the iPhone's).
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
            await library.refreshPlaylists()
        } catch {
            failureText = "\(failure): \(error.localizedDescription)"
            if queued > 1 {
                announcedDrop = generation
                toasts.show("\(failureText)\nYour other changes to this playlist were not saved.")
            } else {
                toasts.show(failureText)
            }
            playlist = (try? await account.client?.playlist(id: id)) ?? before
            failures += 1
            // The writes behind this one are dropped too: their grey rows come back.
            addingEntries = []
        }
    }
}
