import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

extension EnvironmentValues {
    /// Pushes a page onto the window's stack (`WindowNavigation.open`, so back and forward record it).
    @Entry var openLibraryRoute: (LibraryRoute) -> Void = { _ in }
    /// The playlist whose page the list is on: playback started there is a play of it, for the Recently played
    /// sort (D385, `PlaylistPlays`; the iPhone's `playlistPlayedFrom`).
    @Entry var playlistPlayedFrom: String?
}

/// The screens' ways of starting music that fetch the songs first, with the iPhone's messages
/// (`Navinx/Player/PlayerActions.swift`).
extension PlayerModel {
    /// A cover's play disc. Offline, the album's downloaded songs (C10).
    func playAlbum(_ album: Album, client: SubsonicClient?, toasts: ToastCenter, downloads: DownloadModel? = nil) async {
        do {
            guard let client else {
                let songs = OfflineLogic.sortedTracks(downloads?.songsByAlbum[album.id] ?? [])
                guard !songs.isEmpty else { throw SubsonicError.network }
                playInOrder(songs)
                return
            }
            let songs = try await client.albumSongs(albumID: album.id)
            guard !songs.isEmpty else { throw SubsonicError.invalidResponse }
            playInOrder(songs)
        } catch is CancellationError {
        } catch {
            toasts.show("Error loading songs")
        }
    }

    /// A playlist cover's play disc. Offline, its downloaded songs (C10). A start is a play of the playlist for
    /// `profile`'s Recently played sort (D385).
    func playPlaylist(
        _ playlist: Playlist, client: SubsonicClient?, toasts: ToastCenter, downloads: DownloadModel? = nil, profile: ServerProfile?
    ) async {
        do {
            guard let client else {
                let songs = (downloads?.playlist(id: playlist.id)?.songs ?? []).filter { downloads?.isDownloaded($0.id) == true }
                guard !songs.isEmpty else { throw SubsonicError.network }
                playInOrder(songs)
                PlaylistPlays.record(playlist.id, profile: profile)
                return
            }
            let songs = try await client.playlist(id: playlist.id).songs ?? []
            guard !songs.isEmpty else { throw SubsonicError.invalidResponse }
            playInOrder(songs)
            PlaylistPlays.record(playlist.id, profile: profile)
        } catch is CancellationError {
        } catch {
            toasts.show("Error loading songs")
        }
    }

    /// "Add all to queue" on the album and playlist pages.
    func queueUpAll(_ songs: [Song], toasts: ToastCenter) {
        queueUpAll(songs)
        toasts.show(songs.count == 1 ? "1 song added to queue" : "\(songs.count) songs added to queue")
    }

    /// The playlist menu's "Add all to queue": an empty playlist or a failed fetch does nothing.
    func addPlaylistToQueue(_ playlist: Playlist, client: SubsonicClient?, toasts: ToastCenter) async {
        guard let songs = try? await client?.playlist(id: playlist.id).songs, !songs.isEmpty else { return }
        queueUpAll(songs, toasts: toasts)
    }

    /// A song row's double-click or Return: the list from that song; offline, only its downloaded songs (D52).
    func play(_ list: [Song], from index: Int, isOffline: Bool, downloads: DownloadModel) {
        guard list.indices.contains(index) else { return }
        let song = list[index]
        if isOffline {
            guard downloads.isDownloaded(song.id) else { return }
            let playable = OfflineLogic.playable(list, tapped: index, isDownloaded: downloads.isDownloaded)
            playSong(song, playlist: playable.songs, startIndex: playable.index)
        } else {
            playSong(song, playlist: list, startIndex: index)
        }
    }
}

/// The iPhone's `ArtPlayDisc`: the glass play disc in a cover's corner.
struct ArtPlayDisc: View {
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button("Play", systemImage: "play.fill", action: action)
            .labelStyle(.iconOnly)
            .font(.system(size: 14))
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
            .contentShape(.circle)
            .appGlass(in: .circle, interactive: true)
            .buttonStyle(.plain)
            .padding(8)
    }
}

/// The Play and Shuffle capsules (the iPhone's `PlayShuffleRow`, D23): Play starts from the top with shuffle
/// off, Shuffle turns it on; offline, only the downloaded songs.
struct PlayShuffleRow: View {
    let songs: [Song]
    var playTitle = "Play"

    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.playlistPlayedFrom) private var playlistPlayedFrom

    private var playable: [Song] {
        account.isOffline ? songs.filter { downloads.isDownloaded($0.id) } : songs
    }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                capsule(playTitle, icon: "play.fill") {
                    player.playInOrder(playable)
                    notePlay()
                }
                capsule("Shuffle", icon: "shuffle") {
                    player.playShuffled(playable)
                    notePlay()
                }
            }
        }
        .disabled(playable.isEmpty && !songs.isEmpty)
    }

    /// On a playlist's page, a play of it (D385).
    private func notePlay() {
        if let playlistPlayedFrom, !playable.isEmpty { PlaylistPlays.record(playlistPlayedFrom, profile: account.active) }
    }

    private func capsule(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .frame(minWidth: 96)
                .padding(.vertical, 3)
        }
        // Untinted glass and a shaded accent label (M9): the Mac's `.glass` took the accent as its colour.
        .buttonStyle(NeutralGlassButtonStyle())
    }
}

/// The iPhone's `ArtistNames`: one artist opens their page, several are a menu of names (D77), one with no
/// ID is looked up by name.
struct ArtistNames: View {
    let artists: [ArtistCredit]
    var font: Font = .system(size: 13)
    var color: Color = Palette.secondaryText
    var lineLimit = 1

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        Group {
            if artists.isEmpty {
                label("Unknown Artist")
            } else if artists.count == 1 {
                Button { ArtistOpening.open(artists[0], client: account.client, toasts: toasts, route: openRoute) } label: {
                    label(artists[0].name)
                }
                .buttonStyle(.plain)
            } else {
                Menu {
                    ArtistChoiceItems(artists: artists)
                } label: {
                    label(artists.map(\.name).joined(separator: ", "))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text).font(font).foregroundStyle(color).lineLimit(lineLimit)
    }
}

/// Several artists, as menu rows to choose from (D77).
struct ArtistChoiceItems: View {
    let artists: [ArtistCredit]

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        ForEach(Array(artists.enumerated()), id: \.offset) { _, artist in
            Button(artist.name.isEmpty ? "Unknown Artist" : artist.name) {
                ArtistOpening.open(artist, client: account.client, toasts: toasts, route: openRoute)
            }
        }
    }
}

/// By ID, or by searching for the name when there's no ID (the iPhone's).
enum ArtistOpening {
    static func open(_ artist: ArtistCredit, client: SubsonicClient?, toasts: ToastCenter, route: @escaping (LibraryRoute) -> Void) {
        guard artist.id.isEmpty else {
            route(.artist(Artist(id: artist.id, name: artist.name)))
            return
        }
        guard let client, !artist.name.isEmpty else { return }
        Task {
            do {
                let found = try await client.search(artist.name, artistCount: 5, albumCount: 0, songCount: 0).artists
                let match = found.first { $0.name.lowercased() == artist.name.lowercased() } ?? found.first
                if let match {
                    route(.artist(match))
                } else {
                    toasts.show("Artist \"\(artist.name)\" not found")
                }
            } catch {
                toasts.show("Error searching for artist: \(error.localizedDescription)")
            }
        }
    }
}

extension Artist {
    /// The artist's artwork: its cover, its image URL, else the server's `ar-` ID (the iPhone's).
    var artworkReference: String? {
        coverArt ?? artistImageURL ?? (id.isEmpty ? nil : "ar-\(id)")
    }
}

/// The iPhone's error and empty states (`DetailMessage`).
struct DetailMessage: View {
    let icon: String
    let text: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(Palette.secondaryText)
            Text(text)
                .font(.system(size: 20))
                .multilineTextAlignment(.center)
            if let retry {
                Button("Retry", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The iPhone's `PlaylistArtwork`: the playlist's cover, else a mosaic of its songs' covers, else the tile in
/// the accent (D193).
struct PlaylistArtwork: View {
    let playlist: Playlist
    let size: CGFloat
    var cornerRadius: CGFloat = 6
    var flexible = false
    var prominentShadow = false

    var body: some View {
        if let cover = playlist.coverArt, !cover.isEmpty {
            AlbumArtwork(coverArt: cover, size: size, cornerRadius: cornerRadius, flexible: flexible, prominentShadow: prominentShadow)
        } else {
            let covers = Self.mosaic(playlist.songs ?? [])
            switch covers.count {
            case 4: mosaic(covers)
            case 1: AlbumArtwork(coverArt: covers[0], size: size, cornerRadius: cornerRadius, flexible: flexible, prominentShadow: prominentShadow)
            default: placeholderTile
            }
        }
    }

    nonisolated static func mosaic(_ songs: [Song]) -> [String] {
        var seen = Set<String>()
        var covers: [String] = []
        for song in songs {
            let cover = song.coverArt ?? song.id
            if !cover.isEmpty, seen.insert(cover).inserted { covers.append(cover) }
        }
        switch covers.count {
        case 0, 1: return covers
        case 2: return [covers[0], covers[1], covers[1], covers[0]]
        case 3: return [covers[0], covers[1], covers[2], covers[0]]
        default: return Array(covers.prefix(4))
        }
    }

    private func mosaic(_ covers: [String]) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        AlbumArtwork(coverArt: covers[row * 2 + column], size: size / 2, cornerRadius: 0, flexible: true)
                    }
                }
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius))
        .frame(width: flexible ? nil : size, height: flexible ? nil : size)
    }

    private var placeholderTile: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Palette.accent.opacity(0.15))
            .overlay {
                Image(systemName: "music.note.list")
                    .font(.system(size: max(size * 0.4, 10)))
                    .foregroundStyle(Palette.accent)
            }
            .frame(width: flexible ? nil : size, height: flexible ? nil : size)
    }
}

/// An album's card (the iPhone's `AlbumPoster`): the cover with its play disc, the name with the downloaded
/// mark, the artist. A click opens the album; right-click has its batch actions (C48).
struct AlbumPoster: View {
    let album: Album
    /// A line under the artist (the Albums list's year).
    var detail: String?

    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { AlbumArtwork(coverArt: album.coverArt, size: 180, cornerRadius: 8, flexible: true) }
                .overlay(alignment: .bottomTrailing) {
                    ArtPlayDisc {
                        Task { await player.playAlbum(album, client: account.client, toasts: toasts, downloads: downloads) }
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(album.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if downloads.isAlbumDownloaded(album) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.gray)
                            .accessibilityLabel("Downloaded")
                    }
                }
                if album.artist != nil || album.artists != nil {
                    ArtistNames(artists: album.displayArtists, font: .system(size: 12))
                }
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { openRoute(.album(album)) }
        .accessibilityAddTraits(.isButton)
        .albumContextMenu(album)
    }
}

/// Album cards in columns that fill the window (the iPhone's two-column `AlbumWall`, wide).
struct AlbumGrid: View {
    let albums: [Album]
    var detail: ((Album) -> String?)?

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 20)], alignment: .leading, spacing: 22) {
            ForEach(albums) { album in
                AlbumPoster(album: album, detail: detail?(album))
                    .id(album.id)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }
}

/// A page's large title, as Apple Music's pages have it (and the iPhone's `PageTitle`).
struct PageHeading: View {
    let title: String
    var subtitle: String?

    init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 28, weight: .bold))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }
}

/// The iPhone's empty-list message (an icon over a line).
struct EmptyMessage: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(.gray)
            Text(text)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
