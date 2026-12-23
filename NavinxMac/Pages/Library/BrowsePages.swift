import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The browse lists' shared top: the title with its count, the filter field and the sort (D311).
private struct BrowseHeader<SortMenu: View>: View {
    let title: String
    let count: String?
    let placeholder: String
    @Binding var filter: String
    @ViewBuilder let sort: SortMenu

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PageHeading(title, subtitle: count)
            TextField(placeholder, text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
            sort
                .fixedSize()
                .padding(.trailing, 24)
        }
    }
}

/// What a browse list shows while the library hasn't come yet, or has nothing.
private struct BrowseState: View {
    let isEmpty: Bool
    let isLoading: Bool
    let emptyIcon: String
    let emptyText: String

    var body: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isEmpty {
            EmptyMessage(icon: emptyIcon, text: emptyText)
        }
    }
}

/// Albums (D311): the synced library's albums as a grid that fills the window, sorted by name, artist, year or
/// recently added, filtered as one types.
struct AlbumsPage: View {
    @Environment(LibraryModel.self) private var library
    @AppStorage(LibrarySortKeys.albums) private var sortName = "name"
    @State private var filter = ""
    @State private var shown: [Album]?

    private var sort: LibraryBrowse.AlbumSort {
        LibraryBrowse.AlbumSort.allCases.first { "\($0)" == sortName } ?? .name
    }

    private struct Inputs: Equatable {
        let sort: LibraryBrowse.AlbumSort
        let filter: String
        let count: Int
        let synced: Date?
    }

    var body: some View {
        VStack(spacing: 0) {
            BrowseHeader(title: "Albums", count: shown.map { CountText.of($0.count, "album") }, placeholder: "Filter albums", filter: $filter) {
                Picker("Sort by", selection: $sortName) {
                    ForEach(LibraryBrowse.AlbumSort.allCases, id: \.self) { Text($0.title).tag("\($0)") }
                }
            }
            if let shown, !shown.isEmpty {
                ScrollView {
                    AlbumGrid(albums: shown) { album in
                        sort == .year ? album.year.map(String.init) : nil
                    }
                }
            } else {
                BrowseState(
                    isEmpty: shown != nil, isLoading: shown == nil || library.isLoading,
                    emptyIcon: "opticaldisc", emptyText: filter.isEmpty ? "No albums found" : "No results found"
                )
            }
        }
        .pageBackground()
        .navigationTitle("Albums")
        .background { RefreshKey { Task { await library.refresh() } } }
        .task { await library.loadLibraryIfNeeded() }
        .task(id: Inputs(sort: sort, filter: filter, count: library.allAlbums.count, synced: library.lastSynced)) {
            let found = await LibraryBrowse.albumsInBackground(library.allAlbums, sort: sort, filter: filter)
            if !Task.isCancelled, !(found.isEmpty && library.allAlbums.isEmpty && library.isLoading) {
                shown = found
                pageNote("albums shown=\(found.count) of \(library.allAlbums.count) sort=\(sort)")
            }
        }
    }
}

/// Artists (D311): the library's artists as a grid of round pictures, by name or most albums, filtered as one
/// types.
struct ArtistsPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.openLibraryRoute) private var openRoute
    @AppStorage(LibrarySortKeys.artists) private var sortName = "name"
    @State private var filter = ""
    @State private var shown: [Artist]?

    private var sort: LibraryBrowse.ArtistSort {
        LibraryBrowse.ArtistSort.allCases.first { "\($0)" == sortName } ?? .name
    }

    private struct Inputs: Equatable {
        let sort: LibraryBrowse.ArtistSort
        let filter: String
        let count: Int
        let synced: Date?
    }

    var body: some View {
        VStack(spacing: 0) {
            BrowseHeader(title: "Artists", count: shown.map { CountText.of($0.count, "artist") }, placeholder: "Filter artists", filter: $filter) {
                Picker("Sort by", selection: $sortName) {
                    ForEach(LibraryBrowse.ArtistSort.allCases, id: \.self) { Text($0.title).tag("\($0)") }
                }
            }
            if let shown, !shown.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 190), spacing: 20)], alignment: .leading, spacing: 22) {
                        ForEach(shown) { artist in
                            ArtistTile(artist: artist) { openRoute(.artist(artist)) }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }
            } else {
                BrowseState(
                    isEmpty: shown != nil, isLoading: shown == nil || library.isLoading,
                    emptyIcon: "music.mic", emptyText: filter.isEmpty ? "No artists found" : "No results found"
                )
            }
        }
        .pageBackground()
        .navigationTitle("Artists")
        .background { RefreshKey { Task { await library.refresh() } } }
        .task(id: Inputs(sort: sort, filter: filter, count: library.artists.count, synced: library.lastSynced)) {
            let artists = await library.loadedArtists()
            let found = await LibraryBrowse.artistsInBackground(artists, sort: sort, filter: filter)
            if !Task.isCancelled {
                shown = found
                pageNote("artists shown=\(found.count) sort=\(sort)")
            }
        }
    }
}

/// An artist's round picture with the name and album count (Home's "Artists You Love" look, wide).
private struct ArtistTile: View {
    let artist: Artist
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(spacing: 8) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        AlbumArtwork(coverArt: artist.artworkReference, size: 160, cornerRadius: 0, flexible: true)
                            .clipShape(.circle)
                    }
                Text(artist.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if let count = artist.albumCount {
                    Text(CountText.of(count, "album"))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Songs (D311): every song of the synced library as Apple Music's table (title, artist, album, time, plays,
/// year), sorted by any column, filtered as one types. Double-click or Return plays the list as shown from that
/// song; right-click is the song menu.
struct SongsPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @State private var filter = ""
    @State private var rows: [SongTableRow]?
    @State private var sortOrder: [KeyPathComparator<SongTableRow>] = []
    @State private var selection: Set<SongTableRow.ID> = []

    private struct Inputs: Equatable {
        let filter: String
        let count: Int
        let synced: Date?
    }

    var body: some View {
        VStack(spacing: 0) {
            BrowseHeader(title: "Songs", count: rows.map { CountText.of($0.count, "song") }, placeholder: "Filter songs", filter: $filter) {
                EmptyView()
            }
            if let rows, !rows.isEmpty {
                table(rows)
            } else {
                BrowseState(
                    isEmpty: rows != nil, isLoading: rows == nil || library.isLoading,
                    emptyIcon: "music.note", emptyText: filter.isEmpty ? "No songs found" : "No results found"
                )
            }
        }
        .pageBackground()
        .navigationTitle("Songs")
        .background { RefreshKey { Task { await library.refresh() } } }
        .task { await library.loadLibraryIfNeeded() }
        .task(id: Inputs(filter: filter, count: library.allSongs.count, synced: library.lastSynced)) {
            let started = Date()
            let found = await LibraryBrowse.songsInBackground(library.allSongs, filter: filter)
            guard !Task.isCancelled, !(found.isEmpty && library.allSongs.isEmpty && library.isLoading) else { return }
            var built = found.map(SongTableRow.init)
            if !sortOrder.isEmpty { built.sort(using: sortOrder) }
            rows = built
            pageNote("songs table rows=\(built.count) ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
        .onChange(of: sortOrder) { _, order in
            rows?.sort(using: order)
        }
    }

    private func table(_ rows: [SongTableRow]) -> some View {
        Table(of: SongTableRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Title", value: \.title) { row in
                SongTitleCell(song: row.song)
            }
            .width(min: 160, ideal: 280)
            TableColumn("Artist", value: \.artist) { row in
                Text(row.artist).foregroundStyle(Palette.secondaryText)
            }
            .width(min: 100, ideal: 180)
            TableColumn("Album", value: \.album) { row in
                Text(row.album).foregroundStyle(Palette.secondaryText)
            }
            .width(min: 100, ideal: 200)
            TableColumn("Time", value: \.duration) { row in
                Text(row.song.duration == nil ? "" : row.song.formattedDuration)
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryText)
            }
            .width(min: 44, ideal: 54, max: 70)
            TableColumn("Plays", value: \.plays) { row in
                Text(row.plays > 0 ? String(row.plays) : "")
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryText)
            }
            .width(min: 40, ideal: 50, max: 70)
            TableColumn("Year", value: \.year) { row in
                Text(row.year > 0 ? String(row.year) : "")
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryText)
            }
            .width(min: 40, ideal: 50, max: 70)
        } rows: {
            // A row of the selection drags the selection, any other row itself (M7).
            ForEach(rows) { row in
                TableRow(row)
                    .draggable(DragBoard.drag(.songs(selection.contains(row.id) ? selectedSongs(rows) : [row.song])))
            }
        }
        .focusedValue(\.songList, SongListFocus(songs: selectedSongs(rows)))
        .contextMenu(forSelectionType: SongTableRow.ID.self) { ids in
            if ids.count == 1, let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                SongMenuItems(song: row.song)
            }
        } primaryAction: { ids in
            guard let id = ids.first, let index = rows.firstIndex(where: { $0.id == id }) else { return }
            player.play(rows.map(\.song), from: index, isOffline: account.isOffline, downloads: downloads)
        }
    }

    private func selectedSongs(_ rows: [SongTableRow]) -> [Song] {
        selection.isEmpty ? [] : rows.filter { selection.contains($0.id) }.map(\.song)
    }
}

/// A row of the Songs table, with its sortable values.
struct SongTableRow: Identifiable, Sendable {
    let song: Song
    let title: String
    let artist: String
    let album: String
    let duration: Int
    let plays: Int
    let year: Int

    var id: String { song.id }

    init(_ song: Song) {
        self.song = song
        title = song.title
        artist = song.artist ?? ""
        album = song.album ?? ""
        duration = song.duration ?? 0
        plays = song.playCount ?? 0
        year = song.year ?? 0
    }
}

/// The table's title cell: the playing song with the level bars and in the accent, the downloaded mark, greyed
/// offline when it isn't downloaded (as the song rows).
private struct SongTitleCell: View {
    let song: Song

    // Optional (M10): a cell's own hosting view can be updated once more after the table has left the window, without
    // the window's objects; a required one is a crash there (scroll Songs to its end, then pick another page).
    @Environment(PlayerModel.self) private var player: PlayerModel?
    @Environment(AccountModel.self) private var account: AccountModel?
    @Environment(DownloadModel.self) private var downloads: DownloadModel?

    var body: some View {
        if let player, let account, let downloads {
            cell(player: player, account: account, downloads: downloads)
        }
    }

    private func cell(player: PlayerModel, account: AccountModel, downloads: DownloadModel) -> some View {
        let isCurrent = player.currentSong?.id == song.id
        return HStack(spacing: 6) {
            if isCurrent {
                LevelBars(color: Palette.accent, isPlaying: player.isPlaying)
            }
            Text(song.title)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            if downloads.isDownloaded(song.id) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.gray)
                    .accessibilityLabel("Downloaded")
            }
        }
        .opacity(account.isOffline && !downloads.isDownloaded(song.id) ? 0.4 : 1)
    }
}
