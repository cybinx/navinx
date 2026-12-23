import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Liked Songs (the iPhone's `FavoritesView`, "Favorites"): the favourite songs and albums under Songs and
/// Albums, Play All, Shuffle and Download All; offline it says it needs the server; a failed load has Retry.
/// The iPhone's swipe that asks before removing a song is the Delete key here (and the song menu's own row).
struct FavoritesPage: View {
    private enum Segment: Hashable { case songs, albums }

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @State private var segment: Segment = .songs
    @State private var songs: [Song] = []
    @State private var albums: [Album] = []
    @State private var isLoading = true
    @State private var hasLoaded = false
    @State private var failed = false
    @State private var removing: Song?
    @State private var selection: Set<SongListID> = []

    /// A song un-favourited anywhere this run leaves the list.
    private var shownSongs: [Song] { songs.filter { player.latest($0).starred } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PageHeading("Favorites")
                Picker("Favorites", selection: $segment) {
                    Text("Songs").tag(Segment.songs)
                    Text("Albums").tag(Segment.albums)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.trailing, 24)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if account.isOffline {
                DetailMessage(icon: "wifi.slash", text: "Favorites need your server")
            } else if failed {
                DetailMessage(icon: "exclamationmark.circle", text: "Error loading favorites") {
                    Task {
                        isLoading = true
                        await load()
                    }
                }
            } else if segment == .songs {
                songsPage
            } else {
                albumsPage
            }
        }
        .pageBackground()
        .navigationTitle("Favorites")
        .toolbar {
            if !isLoading, !shownSongs.isEmpty, segment == .songs {
                ToolbarItem {
                    Button("Download All Favorites", systemImage: "arrow.down.circle", action: downloadAll)
                        .help("Download All Favorites")
                }
            }
        }
        .task { await load() }
        // Check Again by itself liked songs from the Missing Music list (N84, D352): the page loads again.
        .onReceive(NotificationCenter.default.publisher(for: MissingMusicModel.changed)) { notice in
            guard MissingMusicModel.isFor(notice, account: account.active?.accountKey.mark) else { return }
            if notice.userInfo?["liked"] as? Bool == true { Task { await load() } }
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
            failed = !hasLoaded
        }
        isLoading = false
        pageNote("liked songs=\(songs.count) albums=\(albums.count) failed=\(failed)")
    }

    private func downloadAll() {
        let count = downloads.download(batch: "favorites", name: "Favorites", songs: shownSongs)
        toasts.show(count > 0 ? "Queued \(CountText.of(count, "song")) for download…" : "All favorites are already downloaded")
    }

    @ViewBuilder
    private var songsPage: some View {
        let shown = shownSongs
        if shown.isEmpty {
            EmptyMessage(icon: "heart", text: "No favorite songs yet")
        } else {
            List(selection: $selection) {
                HStack(spacing: 10) {
                    PlayShuffleRow(songs: shown, playTitle: "Play All")
                    Button("Download All", systemImage: "arrow.down.circle", action: downloadAll)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 15))
                        .buttonStyle(NeutralGlassButtonStyle(shape: Circle(), horizontalPadding: 8, verticalPadding: 8))
                        .help("Download All")
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .songListHeaderRow()
                SongListColumnTitles(columns: .mixed)
                    .songListHeaderRow()
                    .padding(.horizontal, 8)
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                    SongListRow(song: song, columns: .mixed).tag(SongListID.song(index))
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .songListActions(songs: shown, selection: $selection, onDelete: { ids in
                if ids.count == 1, let index = ids.first?.index, shown.indices.contains(index) { removing = shown[index] }
            })
        }
    }

    @ViewBuilder
    private var albumsPage: some View {
        if albums.isEmpty {
            EmptyMessage(icon: "opticaldisc", text: "No favorite albums yet")
        } else {
            ScrollView { AlbumGrid(albums: albums) }
        }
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
