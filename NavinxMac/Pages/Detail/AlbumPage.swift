import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The album page (the iPhone's `AlbumView`), laid out as Apple Music's: the cover beside the name, the
/// artist, the summary and Play/Shuffle, then the songs in columns. The toolbar holds the iPhone's actions:
/// the filter, More (Add all to queue, the batch actions), Favorites and the download button.
struct AlbumPage: View {
    let albumID: String

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(SmartDownloads.self) private var smartDownloads
    @Environment(LibraryModel.self) private var library
    @State private var album: Album?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var showsFilter = false
    @State private var query = ""
    @State private var selection: Set<SongListID> = []

    var body: some View {
        // A stack, not a Group: a Group gives its modifiers to each child, so the load ran again when the page came.
        ZStack {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let album {
                page(album)
            } else if loadFailed {
                DetailMessage(icon: "exclamationmark.circle", text: "Error loading album") {
                    Task {
                        isLoading = true
                        await load()
                    }
                }
            } else {
                Text("Album not found").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(album?.name ?? "")
        .task { await load() }
        // N89: its first rows' heads fetched ahead for the own engine, after a second here.
        .preloadsHeads(of: album?.songs ?? [], from: .page)
    }

    /// As the iPhone: gone is "Album not found", another failure an error with Retry; with no server, the
    /// album as saved (D52).
    private func load() async {
        if let client = account.client {
            do {
                let fresh = try await client.album(id: albumID)
                album = fresh
                downloads.refresh(collectionID: fresh.id, songs: fresh.songs)
                loadFailed = false
            } catch {
                loadFailed = album == nil && !DetailLogic.isMissing(error)
            }
        } else {
            album = OfflineLogic.album(
                id: albumID,
                downloaded: downloads.album(id: albumID),
                isComplete: downloads.records.collections[albumID] != nil,
                libraryAlbums: library.allAlbums,
                librarySongs: library.allSongs
            )
        }
        isLoading = false
        pageNote("album songs=\(album?.songs.count ?? -1) failed=\(loadFailed)")
    }

    private func page(_ album: Album) -> some View {
        List(selection: $selection) {
            header(album)
                .songListHeaderRow()
            SongListColumnTitles(columns: .album)
                .songListHeaderRow()
                .padding(.horizontal, 8)
            // A double-click plays the whole album from that song, filtered or not (C85).
            ForEach(DetailLogic.filteredIndexes(album.songs, query: query), id: \.self) { index in
                SongListRow(song: album.songs[index], number: album.songs[index].track, columns: .album)
                    .tag(SongListID.song(index))
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .pageBackground()
        .songListActions(songs: album.songs, selection: $selection)
        .toolbar { toolbar(album) }
    }

    private func header(_ album: Album) -> some View {
        HStack(alignment: .bottom, spacing: 24) {
            AlbumArtwork(coverArt: album.coverArt, size: 220, cornerRadius: 10, prominentShadow: true)
                .overlay(alignment: .bottomTrailing) {
                    if downloads.allDownloaded(album.songs) { DownloadedCoverBadge(style: .album) }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(album.name)
                    .font(.system(size: 26, weight: .bold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                ArtistNames(artists: album.displayArtists, font: .system(size: 18, weight: .semibold), color: Palette.accent)
                Text(DetailLogic.albumSummary(album: album, songs: album.songs))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                PlayShuffleRow(songs: album.songs)
                    .padding(.top, 10)
                if showsFilter {
                    SongFilterField(placeholder: "Filter tracks...", text: $query)
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    @ToolbarContentBuilder
    private func toolbar(_ album: Album) -> some ToolbarContent {
        ToolbarItemGroup {
            Button("Search in album", systemImage: showsFilter ? "magnifyingglass.circle.fill" : "magnifyingglass") {
                showsFilter.toggle()
                if !showsFilter { query = "" }
            }
            .help("Search in album")
            Menu("More options", systemImage: "ellipsis.circle") {
                Button("Add all to queue", systemImage: "text.badge.plus") {
                    player.queueUpAll(album.songs, toasts: toasts)
                }
                BatchItems(source: .album(album))
            }
            .help("More options")
            if account.client != nil {
                Button(album.starred ? "Remove from Favorites" : "Add to Favorites", systemImage: album.starred ? "heart.fill" : "heart") {
                    Task { await toggleFavorite() }
                }
                .foregroundStyle(album.starred ? Palette.accent : .primary)
                .help(album.starred ? "Remove from Favorites" : "Add to Favorites")
                CollectionDownloadButton(target: .album(album))
            }
        }
    }

    /// The heart changes at once and back on failure (the iPhone's).
    private func toggleFavorite() async {
        guard let album, let client = account.client else { return }
        let wasStarred = album.starred
        self.album?.starred = !wasStarred
        do {
            if wasStarred {
                try await client.unstar(albumID: album.id)
            } else {
                try await client.star(albumID: album.id)
            }
            smartDownloads.albumStarChanged(album, isStarred: !wasStarred)
        } catch {
            self.album?.starred = wasStarred
            toasts.show("Failed to update liked status")
        }
    }
}

/// The album and playlist pages' filter (the iPhone's `SongFilterField`): it takes the keyboard as it appears.
struct SongFilterField: View {
    let placeholder: String
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($isFocused)
        }
        .padding(.horizontal, 12)
        .frame(width: 280, height: 30)
        .appGlass(in: .capsule)
        .onAppear { if text.isEmpty { isFocused = true } }
    }
}
