import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The artist page (the iPhone's `ArtistView`): the picture fading into the page with the name, Play/Shuffle
/// and the top five songs, the albums, EPs and singles, similar artists and the biography. The toolbar holds
/// Download All Albums and Add to Queue.
struct ArtistPage: View {
    let artistID: String

    @Environment(AccountModel.self) private var account
    @Environment(LibraryModel.self) private var library
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.openLibraryRoute) private var openRoute
    @State private var artist: Artist?
    @State private var info: ArtistInfo?
    @State private var topSongs: [Song] = []
    @State private var albums: [Album] = []
    @State private var isLoading = true

    var body: some View {
        // A stack, not a Group: a Group gives its modifiers to each child, so the load ran again when the page came.
        ZStack {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let artist {
                page(artist)
            } else {
                Text("Artist not found").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .pageBackground()
        .navigationTitle(artist?.name ?? "")
        // On the page from the start, not only once it has loaded: a toolbar that comes later remakes the page.
        .toolbar {
            if artist != nil, account.client != nil {
                ToolbarItemGroup {
                    Button("Download All Albums", systemImage: "arrow.down.circle") {
                        Task { await downloadDiscography() }
                    }
                    .disabled(albums.isEmpty)
                    .help("Download All Albums")
                    Button("Add to Queue", systemImage: "music.note.list") {
                        Task { await queueUpArtist() }
                    }
                    .disabled(albums.isEmpty)
                    .help("Add to Queue")
                }
            }
        }
        .task { await load() }
    }

    /// Each call fails on its own (the iPhone's); with no server, the saved library's albums (D52).
    private func load() async {
        guard let client = account.client else {
            albums = OfflineLogic.artistAlbums(artistID: artistID, libraryAlbums: library.allAlbums)
            artist = DetailLogic.fallbackArtist(id: artistID, cached: library.artists, songs: library.allSongs, albums: albums)
            isLoading = false
            return
        }
        let id = artistID
        async let found = try? client.artist(id: id)
        async let foundInfo = try? client.artistInfo(id: id)
        async let foundSongs = try? client.topSongs(artistID: id)
        async let foundAlbums = try? client.artistAlbums(artistID: id)
        let (artist, info, songs, albums) = await (found, foundInfo, foundSongs, foundAlbums)
        self.info = info ?? self.info
        topSongs = songs ?? topSongs
        self.albums = albums ?? self.albums
        self.artist = artist ?? self.artist ?? DetailLogic.fallbackArtist(
            id: id, cached: library.artists, songs: library.allSongs, albums: self.albums
        )
        isLoading = false
        pageNote("artist found=\(self.artist != nil) top songs=\(topSongs.count) albums=\(self.albums.count) similar=\(info?.similarArtists.count ?? 0) biography=\(!(info?.biography ?? "").isEmpty)")
    }

    private func page(_ artist: Artist) -> some View {
        let sections = DetailLogic.sections(albums)
        let shownSongs = Array(topSongs.prefix(5))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero(artist)
                if !topSongs.isEmpty {
                    PlayShuffleRow(songs: topSongs)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 8)
                    sectionTitle("Top Songs").padding(.top, 16)
                    // A short list in a page that scrolls: rows that play on a double-click, the song menu on a
                    // right-click (no selection, as five rows need none).
                    VStack(spacing: 0) {
                        ForEach(Array(shownSongs.enumerated()), id: \.element.id) { index, song in
                            SongListRow(song: song, columns: .mixed)
                                .padding(.horizontal, 24)
                                .onTapGesture(count: 2) {
                                    player.play(topSongs, from: index, isOffline: account.isOffline, downloads: downloads)
                                }
                                .contextMenu { SongMenuItems(song: song) }
                        }
                    }
                    Color.clear.frame(height: 24)
                }
                albumSection("Albums", sections.albums)
                albumSection("EPs", sections.eps)
                albumSection("Singles", sections.singles)
                similarArtists
                let biography = DetailLogic.plainBiography(info?.biography ?? "")
                if !biography.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("About \(artist.name)").font(.system(size: 22, weight: .bold))
                        Text(biography)
                            .font(.system(size: 14))
                            .lineSpacing(6)
                            .opacity(0.8)
                            .textSelection(.enabled)
                            .frame(maxWidth: 720, alignment: .leading)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                }
                Color.clear.frame(height: 24)
            }
        }
    }

    private func hero(_ artist: Artist) -> some View {
        AlbumArtwork(coverArt: DetailLogic.artistArt(artist, info: info), size: 300, cornerRadius: 0, flexible: true)
            .frame(height: 300)
            .frame(maxWidth: .infinity)
            .clipped()
            .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottomLeading) {
                Text(artist.name)
                    .font(.system(size: 34, weight: .bold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
    }

    private func downloadDiscography() async {
        guard let client = account.client else { return }
        var songCount = 0
        for album in albums {
            guard let full = try? await client.album(id: album.id), !full.songs.isEmpty else { continue }
            songCount += downloads.download(album: full, songs: full.songs)
        }
        if songCount > 0 { toasts.show("Queued \(CountText.of(songCount, "song")) from \(CountText.of(albums.count, "album")) for download…") }
    }

    private func queueUpArtist() async {
        guard let client = account.client else { return }
        toasts.show(artist.map { "Adding all songs by \($0.name) to the queue…" } ?? "Adding all songs to the queue…")
        do {
            var songs: [Song] = []
            for album in albums {
                songs += try await client.albumSongs(albumID: album.id)
            }
            player.queueUpAll(songs)
            toasts.show("Added \(CountText.of(songs.count, "song")) to the queue")
        } catch {
            toasts.show("Failed adding artist to Queue")
        }
    }

    /// The server's similar artists that are in the library (C35, D142).
    @ViewBuilder
    private var similarArtists: some View {
        if let similar = info?.similarArtists, !similar.isEmpty {
            HorizontalSection(title: "Similar Artists", horizontalPadding: 24, posterSide: 160) {
                ForEach(similar) { artist in
                    CoverCard(
                        title: artist.name,
                        subtitle: "Artist",
                        coverArt: artist.artworkReference,
                        size: 160,
                        isRound: true,
                        onTap: { openRoute(.artist(artist)) }
                    )
                }
            }
            .padding(.bottom, 24)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 22, weight: .bold))
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
    }

    /// A sideways row of releases as Home's album rows, newest first, with the year under each name (N101, D386).
    @ViewBuilder
    private func albumSection(_ title: String, _ albums: [Album]) -> some View {
        if !albums.isEmpty {
            HorizontalSection(title: title, horizontalPadding: 24, posterSide: Self.posterSide) {
                ForEach(albums) { album in
                    CoverCard(
                        title: album.name,
                        subtitle: DetailLogic.releaseYear(album).map(String.init),
                        coverArt: album.coverArt,
                        size: Self.posterSide,
                        onTap: { openRoute(.album(album)) },
                        onPlay: { Task { await player.playAlbum(album, client: account.client, toasts: toasts, downloads: downloads) } },
                        isDownloaded: downloads.isAlbumDownloaded(album)
                    )
                    .albumContextMenu(album)
                }
            }
            .padding(.bottom, 24)
        }
    }

    /// Home's album cards' width.
    private static let posterSide: CGFloat = 170
}
