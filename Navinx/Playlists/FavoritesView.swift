import AppCore
import ImportKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Flutter `FavoritesScreen`: the favourite songs and albums, under a segmented control. Where Flutter
/// shows empty lists after a failed load (and offline), this says so, with a Retry, or that it needs the server.
struct FavoritesView: View {
    private enum Page: Hashable { case songs, albums }

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @State private var page: Page = .songs
    @State private var songs: [Song] = []
    @State private var albums: [Album] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var failed = false
    @State private var removing: Song?
    /// The server's section for missing songs, when it offers one to this account (C117).
    @Environment(\.serverMissing) private var serverMissing
    /// The phone's Missing Music list (N84, D353): liked songs from an import that aren't on the server
    /// yet, greyed in a group of their own after the liked songs.
    @State private var missing = MissingMusicModel()
    /// The grey row being checked with the server.
    @State private var checkingRow: String?
    /// Grey rows on their way to being liked: hidden meanwhile.
    @State private var likingEntries: Set<UUID> = []
    /// Another version of a grey row's song is on the server: asked before it is liked.
    @State private var closeMatch: CloseLike?
    /// The grey row whose song is being chosen on the server.
    @State private var choosingFor: MissingLiked.Row?

    private struct CloseLike: Identifiable {
        let arrival: Arrival
        let row: MissingLiked.Row
        var id: String { row.id }
    }

    /// A song un-favourited anywhere this run leaves the list. Flutter's stayed until the page reopened.
    private var shownSongs: [Song] { songs.filter { player.latest($0).starred } }

    var body: some View {
        VStack(spacing: 0) {
            // The page's own title, so it moves with the page in a push and a pop (C66).
            PageTitle("Favorites")
            Picker("Favorites", selection: $page) {
                Text("Songs").tag(Page.songs)
                Text("Albums").tag(Page.albums)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if account.isOffline {
                // The favourites are the server's list; downloads aren't kept as one.
                DetailMessage(icon: "wifi.slash", text: "Favorites need your server")
            } else if failed {
                DetailMessage(icon: "exclamationmark.circle", text: "Error loading favorites") {
                    Task {
                        isLoading = true
                        await load()
                    }
                }
            } else if page == .songs {
                songsPage
            } else {
                albumsPage
            }
        }
        .background(Palette.background)
        .ownPageTitle("Favorites")
        .toolbar {
            if !isLoading, !shownSongs.isEmpty, page == .songs {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Download All Favorites", systemImage: "arrow.down.circle", action: downloadAll)
                }
            }
        }
        .task { await load() }
        .onAppear { missing.load(account: account.active?.accountKey.mark) }
        .onChange(of: account.active?.accountKey.mark) { missing.load(account: account.active?.accountKey.mark) }
        // The list changed elsewhere; Check Again by itself may have liked songs (N84, D352).
        .onReceive(NotificationCenter.default.publisher(for: MissingMusicModel.changed)) { notice in
            guard MissingMusicModel.isFor(notice, account: missing.account) else { return }
            missing.reload()
            if notice.userInfo?["liked"] as? Bool == true { Task { await load() } }
        }
        .alert("Add this version?", isPresented: Binding(get: { closeMatch != nil }, set: { if !$0 { closeMatch = nil } }), presenting: closeMatch) { close in
            Button("Not Now", role: .cancel) {}
            Button("Add") { like(songID: close.arrival.foundID, row: close.row) }
        } message: { close in
            Text("On your server: " + [close.arrival.foundTitle, close.arrival.foundAlbum].compactMap { $0 }.joined(separator: " · "))
        }
        .sheet(item: $choosingFor) { row in
            ServerSongPicker(entry: row.entry, missingFrom: "Missing from Liked Songs") { song in like(songID: song.id, row: row) }
        }
        .alert(
            "Remove from Favorites?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { song in
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { remove(song) }
        } message: { song in
            Text("Do you want to remove \"\(song.title)\" from favorites?")
        }
    }

    private func load() async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            let starred = try await client.starred()
            songs = starred.songs
            albums = starred.albums
            hasLoaded = true
            failed = false
        } catch {
            // The lists already shown stay, if there are any.
            failed = !hasLoaded
        }
        isLoading = false
    }

    /// Flutter `_downloadAllFavorites`, through the albums' queue: it says so at once and skips the
    /// songs already there (Flutter fetched every one, one at a time, then said "Queued").
    private func downloadAll() {
        let count = downloads.download(batch: "favorites", name: "Favorites", songs: shownSongs)
        toasts.show(count > 0 ? "Queued \(CountText.of(count, "song")) for download…" : "All favorites are already downloaded")
    }

    @ViewBuilder
    private var songsPage: some View {
        let shown = shownSongs
        let greys = missingRows
        if shown.isEmpty && greys.isEmpty {
            emptyMessage(icon: "heart", text: "No favorite songs yet")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    if !shown.isEmpty {
                        HStack(spacing: 10) {
                            PlayShuffleRow(songs: shown, playTitle: "Play All")
                            Button("Download All", systemImage: "arrow.down.circle", action: downloadAll)
                                .labelStyle(.iconOnly)
                                .font(.system(size: 17))
                                .foregroundStyle(.tint)
                                .appGlassButtonStyle()
                                .buttonBorderShape(.circle)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song, list: shown, index: index, showsAlbum: true)
                            .modifier(SwipeToRemove(systemImage: "heart.slash", slidesAway: false) { removing = song })
                    }
                    if !greys.isEmpty { missingSection(greys) }
                }
            }
        }
    }

    // MARK: Missing liked songs (N84, D353)

    /// The liked songs an import remembers as missing, without those on their way to being liked. Online
    /// only (offline the page says it needs the server).
    private var missingRows: [MissingLiked.Row] {
        guard MissingLiked.shows(isOnline: account.client != nil) else { return [] }
        return MissingLiked.rows(missing.list).filter { $0.entryIDs.allSatisfy { !likingEntries.contains($0) } }
    }

    /// The group after the liked songs: its quieter count ("3 missing"), then the grey rows, with a
    /// playlist's grey rows' actions (C79, C116, C117).
    private func missingSection(_ rows: [MissingLiked.Row]) -> some View {
        VStack(spacing: 0) {
            Text(MissingPlacement.countText(rows.count) ?? "")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.secondaryText.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 20)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("likedMissingCount")
            ForEach(rows) { row in
                MissingSongRow(entry: row.entry, isChecking: checkingRow == row.id) { check(row) }
                    .modifier(SwipeToRemove(systemImage: "minus.circle", actionName: "Forget") { forget(row) })
                    .modifier(QueueSwipe(isEnabled: true, systemImage: "magnifyingglass") { choosingFor = row })
                    .accessibilityAction(named: "Choose from Server") { choosingFor = row }
                    .contextMenu {
                        Button("Choose from Server\u{2026}", systemImage: "magnifyingglass") { choosingFor = row }
                        if let serverMissing {
                            Button(serverMissing.showLabel, systemImage: serverMissing.tabSymbol) {
                                serverMissing.open(row.entry.artist)
                            }
                        }
                        Button("Forget", systemImage: "minus.circle", role: .destructive) { forget(row) }
                    }
            }
        }
    }

    /// A grey row's tap: is it on the server now? Sure: liked at once; another version: asked first.
    private func check(_ row: MissingLiked.Row) {
        guard checkingRow == nil, let client = account.client else { return }
        checkingRow = row.id
        Task {
            let answer = await MissingAdding.check(row.entry, in: row.group, search: ImportServerLink(client: client))
            checkingRow = nil
            switch answer {
            case .arrived(let arrival): like(songID: arrival.foundID, row: row)
            case .close(let arrival): closeMatch = CloseLike(arrival: arrival, row: row)
            case .notYet: toasts.show("Not on your server yet.")
            case .notChecked: toasts.show("Couldn't be checked with your server.")
            }
        }
    }

    /// Likes the server's song for a grey row; the row leaves the Missing Music list once the server has
    /// it. A song already liked isn't liked twice (a like is a switch).
    private func like(songID: String, row: MissingLiked.Row) {
        guard let client = account.client else { return }
        let entries = Set(row.entryIDs)
        likingEntries.formUnion(entries)
        MissingMusicModel.writesUnderWay += 1
        Task {
            defer {
                MissingMusicModel.writesUnderWay -= 1
                likingEntries.subtract(entries)
            }
            do {
                let song = try await client.song(id: songID)
                if !player.latest(song).starred { try await player.toggleFavorite(for: song) }
                missing.update { $0.liked(entries) }
                toasts.show("Added to Liked Songs")
                await load()
            } catch {
                toasts.show("Error: \(error.localizedDescription)")
            }
        }
    }

    /// The swipe's Forget: off the Missing Music list, nothing on the server changes.
    private func forget(_ row: MissingLiked.Row) {
        missing.update { $0.liked(Set(row.entryIDs)) }
    }

    @ViewBuilder
    private var albumsPage: some View {
        if albums.isEmpty {
            emptyMessage(icon: "opticaldisc", text: "No favorite albums yet")
        } else {
            ScrollView {
                AlbumWall(albums: albums, cellRatio: 0.75)
            }
        }
    }

    private func emptyMessage(icon: String, text: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 64))
                .foregroundStyle(.gray)
            Text(text)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func remove(_ song: Song) {
        Task {
            do {
                try await player.toggleFavorite(for: song)
                toasts.show("Removed from favorites")
            } catch {
                toasts.show("Failed to remove: \(error.localizedDescription)")
            }
        }
    }
}

/// Flutter's album grids: two columns of `AlbumCard`s, in cells 0.76 as wide as they're tall (Favorites:
/// 0.75). The cover takes what the text leaves of the cell's height, so it's narrower than the cell,
/// as measured from Flutter's: 150 pt in a 177 pt cell, which leaves room for the A–Z index.
struct AlbumWall: View {
    let albums: [Album]
    var cellRatio: CGFloat = 0.76

    private static let textHeight: CGFloat = 83

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 2), spacing: 16) {
            ForEach(albums) { album in
                Color.clear
                    .aspectRatio(cellRatio, contentMode: .fit)
                    .overlay {
                        GeometryReader { cell in
                            AlbumPoster(album: album, artSide: cell.size.height - Self.textHeight)
                        }
                    }
                    .id(album.id)
            }
        }
        .padding(16)
    }
}
