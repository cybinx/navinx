import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Home (the iPhone's `HomeView`, Flutter `HomeScreen`): the chips, the recap's banner in season (C23, D92), the
/// quick-access grid, then the rows in the iPhone's order; offline every row keeps only what's downloaded (C10).
/// The toolbar has History (the iPhone's clock); Settings is the Mac's own window (Cmd-,). Cmd-R loads again and
/// reshuffles the rows (the iPhone's pull, N78, D302).
struct HomePage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(RecommendationModel.self) private var recommendations
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(PinnedPlaylistsModel.self) private var pinnedPlaylists
    @Environment(DownloadModel.self) private var downloads
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.openLibraryRoute) private var openRoute
    @State private var category: HomeCategory = .all
    @State private var feed = HomeFeed()
    @State private var refreshes = 0
    @Environment(\.openWindow) private var openWindow
    @State private var showsRecapBanner = false
    /// The mixes whose row or tile is in sight (N89): their first songs' heads are fetched ahead.
    @State private var mixesInSight: Set<String> = []
    @AppStorage(PinnedPlaylistsModel.showOnHomeKey) private var showsPinnedPlaylists = false

    private let posterSide: CGFloat = 170
    private let artistPosterSide: CGFloat = 150

    private var songs: [Song] { library.allSongs.isEmpty ? library.randomSongs : library.allSongs }

    private var feedSeed: FeedSeed {
        FeedSeed(day: .now, account: account.active?.accountKey.mark ?? "", refreshes: refreshes)
    }

    private var feedKey: String {
        HomeFeed.key(
            data: recommendations.data,
            songCount: songs.count,
            isLibraryWhole: !library.allSongs.isEmpty && !library.isFillingSongs,
            seed: feedSeed
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeading("Navinx")
                chips
                if isFirstLoad {
                    skeleton
                } else if isEmptyAfterLoad {
                    DetailMessage(icon: "music.note", text: "Nothing to show yet") {
                        Task { await library.refresh() }
                    }
                    .padding(.top, 100)
                } else {
                    sections
                }
            }
        }
        // N89: the first song of each mix in sight, fetched ahead for the own engine.
        .preloadsHeads(of: feed.mixes.filter { mixesInSight.contains($0.id) }.compactMap(\.songs.first), from: .home)
        .pageBackground()
        .navigationTitle("Home")
        .toolbar {
            ToolbarItem {
                Button("History", systemImage: "clock") { openRoute(.history) }
                    .help("History")
            }
        }
        .background {
            RefreshKey {
                Task {
                    await library.refresh()
                    refreshes += 1
                }
            }
        }
        .task(id: RecapBannerKey(songs: library.allSongs.count, synced: library.lastSynced)) {
            let today = RecapSeason.today
            guard RecapSeason.isInSeason(today) else {
                showsRecapBanner = false
                return
            }
            let songs = library.allSongs
            showsRecapBanner = await Task.detached(priority: .utility) {
                RecapSeason.showsBanner(on: today, songs: songs)
            }.value
        }
        .task(id: feedKey) { await rankFeed() }
        .task(id: showsPinnedPlaylists ? pinnedPlaylists.loadKey(library.playlists) : "") {
            guard showsPinnedPlaylists else { return }
            await pinnedPlaylists.loadSongs(library.playlists, client: account.client)
        }
    }

    private var shown: OfflineLogic.Home {
        let all = OfflineLogic.Home(latestAlbums: library.latestAlbums, playlists: library.playlists, feed: feed)
        guard account.isOffline else { return all }
        return OfflineLogic.home(
            latestAlbums: all.latestAlbums,
            playlists: all.playlists,
            feed: feed,
            downloadedIDs: downloads.downloadedIDs,
            downloadedAlbumIDs: Set(downloads.songsByAlbum.keys),
            isPlaylistDownloaded: { downloads.allDownloaded(downloads.playlist(id: $0.id)?.songs ?? []) }
        )
    }

    private func favoriteRows(_ shown: OfflineLogic.Home) -> [Playlist] {
        guard account.isOffline else { return pinnedPlaylists.homeRows(library.playlists) }
        return shown.playlists
            .filter { pinnedPlaylists.isFavorite($0.id) }
            .compactMap { downloads.playlist(id: $0.id) }
    }

    private var isFirstLoad: Bool {
        library.isLoading && !library.isInitialized && library.latestAlbums.isEmpty && library.playlists.isEmpty
    }

    private var isEmptyAfterLoad: Bool {
        account.client != nil && library.isInitialized && !library.isLoading && !library.isSyncingQuietly
            && library.latestAlbums.isEmpty && library.playlists.isEmpty && library.artists.isEmpty
            && library.allSongs.isEmpty && library.randomSongs.isEmpty
    }

    private func rankFeed() async {
        let data = recommendations.data
        let songs = songs
        let hour = Calendar.current.component(.hour, from: .now)
        let seed = feedSeed
        let ranked = await Task.detached(priority: .userInitiated) {
            HomeFeed.make(data: data, songs: songs, hour: hour, seed: seed)
        }.value
        if !Task.isCancelled {
            feed = ranked
            pageNote("home rows: made for you \(ranked.personalized.count), listen again \(ranked.replayPicks.count), top hits \(ranked.heavyRotation.count), mixes \(ranked.mixes.count); latest albums \(library.latestAlbums.count), playlists \(library.playlists.count), artists \(library.artists.count); recap banner \(showsRecapBanner)")
        }
    }

    // MARK: Chips

    private var chips: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(HomeCategory.allCases, id: \.self) { chip in
                    Button { category = chip } label: {
                        Text(chip.title).font(.system(size: 13, weight: .semibold))
                    }
                    .filterChipStyle(selected: category == chip)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    // MARK: Sections, in the iPhone's order

    private var sections: some View {
        let shown = shown
        let feed = shown.feed
        return LazyVStack(alignment: .leading, spacing: 28) {
            if showsRecapBanner {
                RecapBanner(year: RecapSeason.year(for: RecapSeason.today)) { openWindow(id: RecapWindow.id) }
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
            }
            if category.showsMusic { quickAccess(shown) }
            if category.showsPlaylists, showsPinnedPlaylists {
                ForEach(favoriteRows(shown)) { playlist in
                    songSection(playlist.name, playlist.songs ?? [], playlistID: playlist.id) { openRoute(.playlist(playlist)) }
                }
            }
            if category.showsMusic, !shown.latestAlbums.isEmpty { jumpBackIn(shown.latestAlbums) }
            if category.showsMadeForYou, !feed.personalized.isEmpty {
                songSection("Made For You", feed.personalized)
            }
            if category.showsMusic, !feed.replayPicks.isEmpty {
                songSection("Listen Again", feed.replayPicks)
            }
            if category.showsMadeForYou, !feed.heavyRotation.isEmpty {
                songSection("Your Top Hits", feed.heavyRotation)
            }
            if category.showsPlaylists, !shown.playlists.isEmpty { yourPlaylists(shown.playlists) }
            if category.showsMadeForYou {
                ForEach(feed.mixes.prefix(4)) { mix in
                    songSection(mix.name, mix.songs).watchedAsMix(mix.id, in: $mixesInSight)
                }
            }
            if category.showsMusic, !library.artists.isEmpty { artistsYouLove }
        }
        .padding(.top, 8)
        .padding(.bottom, 40)
    }

    /// Liked Songs, two playlists, three recent albums (or mixes), in columns that fill the window.
    private func quickAccess(_ shown: OfflineLogic.Home) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
            ShortcutTile(title: "Liked Songs", onTap: { navigation.select(.liked) }) {
                LinearGradient(colors: [Color(hex: 0x450AF5), Color(hex: 0x8E8EE5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.white)
                    }
            }
            ForEach(shown.playlists.prefix(2)) { playlist in
                ShortcutTile(title: playlist.name, onTap: { openRoute(.playlist(playlist)) }) {
                    AlbumArtwork(coverArt: playlist.coverArt, size: 56, cornerRadius: 0)
                }
                .playlistContextMenu(playlist)
            }
            if shown.latestAlbums.isEmpty {
                ForEach(shown.feed.mixes.prefix(3)) { mix in
                    ShortcutTile(title: mix.name, onTap: { play(mix.songs.first, in: mix.songs) }) {
                        AlbumArtwork(coverArt: mix.songs.first?.coverArt, size: 56, cornerRadius: 0)
                    }
                    .watchedAsMix(mix.id, in: $mixesInSight)
                }
            } else {
                ForEach(shown.latestAlbums.prefix(3)) { album in
                    ShortcutTile(title: album.name, onTap: { openRoute(.album(album)) }) {
                        AlbumArtwork(coverArt: album.coverArt, size: 56, cornerRadius: 0)
                    }
                    .albumContextMenu(album)
                }
            }
        }
        .padding(.horizontal, 24)
    }

    private func jumpBackIn(_ albums: [Album]) -> some View {
        HorizontalSection(title: "Jump back in", horizontalPadding: 24, posterSide: posterSide) {
            ForEach(albums.prefix(12)) { album in
                CoverCard(
                    title: album.name,
                    subtitle: album.artist,
                    coverArt: album.coverArt,
                    size: posterSide,
                    onTap: { openRoute(.album(album)) },
                    onPlay: { Task { await player.playAlbum(album, client: account.client, toasts: toasts, downloads: downloads) } }
                )
                .albumContextMenu(album)
            }
        }
    }

    private func yourPlaylists(_ playlists: [Playlist]) -> some View {
        HorizontalSection(title: "Your Playlists", horizontalPadding: 24, posterSide: posterSide) {
            ForEach(playlists.prefix(12)) { playlist in
                CoverCard(title: playlist.name, subtitle: "Playlist • Navinx", size: posterSide, onTap: { openRoute(.playlist(playlist)) }) {
                    PlaylistArtwork(playlist: playlist, size: posterSide - 30, cornerRadius: 4)
                }
                .playlistContextMenu(playlist)
            }
        }
    }

    private var artistsYouLove: some View {
        HorizontalSection(title: "Artists You Love", horizontalPadding: 24, posterSide: artistPosterSide) {
            ForEach(library.artists.prefix(10), id: \.listKey) { artist in
                CoverCard(
                    title: artist.name,
                    subtitle: "Artist",
                    coverArt: artist.artworkReference,
                    size: artistPosterSide,
                    isRound: true,
                    onTap: { openRoute(.artist(artist)) }
                )
            }
        }
    }

    /// A card plays the row as a queue, from that song; right-click is the song menu. A favourite playlist's row
    /// (`playlistID`) is a play of that playlist (D385).
    private func songSection(_ title: String, _ songs: [Song], playlistID: String? = nil, onShowAll: (() -> Void)? = nil) -> some View {
        HorizontalSection(title: title, horizontalPadding: 24, posterSide: posterSide, onShowAll: onShowAll) {
            ForEach(Array(songs.prefix(12).enumerated()), id: \.offset) { _, song in
                CoverCard(
                    title: song.title,
                    subtitle: song.artist,
                    coverArt: song.coverArt,
                    size: posterSide,
                    onTap: { play(song, in: songs, playlistID: playlistID) },
                    onPlay: { play(song, in: songs, playlistID: playlistID) }
                )
                .contextMenu { SongMenuItems(song: song) }
            }
        }
    }

    private func play(_ song: Song?, in songs: [Song], playlistID: String? = nil) {
        guard let song else { return }
        player.playSong(song, playlist: songs)
        if let playlistID { PlaylistPlays.record(playlistID, profile: account.active) }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 6).fill(Palette.fieldFill).frame(height: 56)
                }
            }
            RoundedRectangle(cornerRadius: 4).fill(Palette.fieldFill).frame(width: 140, height: 20).padding(.top, 24)
            HStack(spacing: 16) {
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 8).fill(Palette.fieldFill).frame(width: 150, height: 170)
                }
            }
            .padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}

private struct RecapBannerKey: Hashable {
    let songs: Int
    let synced: Date?
}

private extension View {
    /// N89: notes the mix `id` as in sight while this row or tile is.
    func watchedAsMix(_ id: String, in sight: Binding<Set<String>>) -> some View {
        onAppear { sight.wrappedValue.insert(id) }
            .onDisappear { sight.wrappedValue.remove(id) }
    }
}
