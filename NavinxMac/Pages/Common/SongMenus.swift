import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The song menu (the iPhone's `SongOptionsItems`, D30, D142), here as the right-click menu and the row's ⋯:
/// Liked Songs, Play Next, Add to Queue, Add to Playlist, Go to Album, Go to Artist, Rate Song (with ratings
/// on), the download's row, and Song Info last in its own section.
struct SongMenuItems: View {
    let song: Song

    @Environment(PlayerModel.self) private var player
    @Environment(SongSheets.self) private var sheets
    @Environment(ToastCenter.self) private var toasts
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.openLibraryRoute) private var openRoute
    /// Settings' "Show Star Ratings": off, there's no "Rate Song" (D213).
    @AppStorage(PlayerDisplayOptions.showsRatingStars) private var showsStarRatings = false

    var body: some View {
        let song = player.latest(song)
        let rating = song.userRating ?? 0
        Button(
            song.starred ? "Remove from Liked Songs" : "Add to Liked Songs",
            systemImage: song.starred ? "heart.fill" : "heart"
        ) {
            toggleFavorite(song)
        }
        Button("Play Next", systemImage: "play.fill") { player.queueUpNext(song) }
        Button("Add to Queue", systemImage: "music.note.list") { player.queueUp(song) }
        Button("Add to Playlist", systemImage: "text.badge.plus") {
            sheets.playlistRequest = PlaylistRequest(song: song, title: "Add to Playlist")
        }
        Button("Go to Album", systemImage: "opticaldisc") {
            guard let albumID = song.albumID else { return }
            openRoute(.album(Album(id: albumID, name: song.album ?? "")))
        }
        .disabled(song.albumID == nil)
        goToArtist(song)
        if showsStarRatings {
            Menu(rating > 0 ? "Rate Song (\(rating) \(rating == 1 ? "star" : "stars"))" : "Rate Song", systemImage: rating > 0 ? "star.fill" : "star") {
                ratingItems(song, current: rating)
            }
        }
        downloadItem(song)
        Section {
            Button("Song Info", systemImage: "info.circle") { sheets.infoSong = song }
        }
    }

    /// Download, "Downloading... N%", or Downloaded (which asks before removing); nothing offline.
    @ViewBuilder
    private func downloadItem(_ song: Song) -> some View {
        if !account.isOffline {
            if downloads.isDownloaded(song.id) {
                Button("Downloaded", systemImage: "checkmark.circle.fill") {
                    sheets.removingDownload = song
                }
            } else if downloads.isSongDownloading(song.id) {
                let percent = Int((downloads.songProgress[song.id] ?? 0) * 100)
                Button("Downloading... \(percent)%", systemImage: "arrow.down.circle") {}
                    .disabled(true)
            } else {
                Button("Download", systemImage: "arrow.down.circle") { downloads.downloadSong(song) }
            }
        }
    }

    @ViewBuilder
    private func ratingItems(_ song: Song, current: Int) -> some View {
        ForEach((1...5).reversed(), id: \.self) { stars in
            Button {
                rate(song, stars)
            } label: {
                if stars == current {
                    Label(starsText(stars), systemImage: "checkmark")
                } else {
                    Text(starsText(stars))
                }
            }
        }
        if current > 0 {
            Button("Remove Rating") { rate(song, 0) }
        }
    }

    private func starsText(_ stars: Int) -> String {
        String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars)
    }

    private func toggleFavorite(_ song: Song) {
        Task {
            do {
                try await player.toggleFavorite(for: song)
                toasts.show(song.starred ? "Removed from Liked Songs" : "Added to Liked Songs")
            } catch {
                toasts.show("Error: \(error.localizedDescription)")
            }
        }
    }

    private func rate(_ song: Song, _ stars: Int) {
        Task {
            do {
                try await player.rate(song, rating: stars)
                toasts.show(stars > 0 ? "Rated \(stars) \(stars == 1 ? "star" : "stars")" : "Rating removed")
            } catch {
                toasts.show("Failed to set rating: \(error.localizedDescription)")
            }
        }
    }

    @ViewBuilder
    private func goToArtist(_ song: Song) -> some View {
        let artists = song.displayArtists
        if artists.count > 1 {
            Menu("Go to Artist", systemImage: "person") { ArtistChoiceItems(artists: artists) }
        } else {
            Button("Go to Artist", systemImage: "person") {
                if let artist = artists.first {
                    ArtistOpening.open(artist, client: account.client, toasts: toasts, route: openRoute)
                }
            }
            .disabled(artists.isEmpty)
        }
    }
}

// MARK: - What the menus open

struct PlaylistRequest: Identifiable {
    let id = UUID()
    let song: Song
    let title: String
}

/// Several selected songs (the Song menu, M7), for the playlist chosen next.
struct SongsRequest: Identifiable {
    let id = UUID()
    let songs: [Song]
}

/// Every song of an album or a playlist, for the playlist chosen next (C48).
struct BatchRequest: Identifiable {
    let id = UUID()
    let source: BatchSource
}

/// What the menus open once they've closed (a menu's own content can't present anything): one for the window.
@Observable
final class SongSheets {
    var playlistRequest: PlaylistRequest?
    var batchRequest: BatchRequest?
    var songsRequest: SongsRequest?
    var removingDownload: Song?
    var infoSong: Song?
    fileprivate var duplicate: Duplicate?

    fileprivate struct Duplicate {
        let song: Song
        let playlist: Playlist
    }

    /// One song onto a playlist with the song menu's duplicate question (a drop onto a sidebar playlist, M7).
    func add(_ song: Song, to playlist: Playlist) {
        pendingAdd = (song, playlist)
    }

    fileprivate var pendingAdd: (song: Song, playlist: Playlist)?
}

extension View {
    func songSheets(_ sheets: SongSheets) -> some View {
        modifier(SongSheetsModifier(sheets: sheets))
    }
}

private struct SongSheetsModifier: ViewModifier {
    let sheets: SongSheets

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(LibraryModel.self) private var library
    @Environment(DownloadModel.self) private var downloads

    func body(content: Content) -> some View {
        @Bindable var sheets = sheets
        content
            .environment(sheets)
            .sheet(item: $sheets.playlistRequest) { request in
                PlaylistChooser(title: request.title) { playlist in
                    sheets.playlistRequest = nil
                    Task { await choose(playlist, for: request.song) }
                }
            }
            .sheet(item: $sheets.batchRequest) { request in
                PlaylistChooser(title: "Add to Playlist") { playlist in
                    sheets.batchRequest = nil
                    Task { await addAll(request.source, to: playlist) }
                }
            }
            .sheet(item: $sheets.songsRequest) { request in
                PlaylistChooser(title: "Add to Playlist") { playlist in
                    sheets.songsRequest = nil
                    Task { await SongDrops.add(request.songs, to: playlist, account: account, library: library, toasts: toasts) }
                }
            }
            .onChange(of: sheets.pendingAdd?.song.id) {
                guard let pending = sheets.pendingAdd else { return }
                sheets.pendingAdd = nil
                Task { await choose(pending.playlist, for: pending.song) }
            }
            .sheet(item: $sheets.infoSong) { song in
                SongInfoView(song: song)
            }
            .alert(
                "Already in playlist",
                isPresented: Binding(get: { sheets.duplicate != nil }, set: { if !$0 { sheets.duplicate = nil } }),
                presenting: sheets.duplicate
            ) { duplicate in
                Button("Cancel", role: .cancel) {}
                Button("Add anyway") { Task { await add(duplicate.song, to: duplicate.playlist) } }
            } message: { duplicate in
                Text("\"\(duplicate.song.title)\" is already in \"\(duplicate.playlist.name)\". Do you still want to add it?")
            }
            .alert(
                "Remove Download",
                isPresented: Binding(get: { sheets.removingDownload != nil }, set: { if !$0 { sheets.removingDownload = nil } }),
                presenting: sheets.removingDownload
            ) { song in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    downloads.removeSong(song.id)
                    toasts.show("Download removed")
                }
            } message: { _ in
                Text("Remove this song from offline storage?")
            }
    }

    /// Closes the sheet, checks for a duplicate, and adds; if the check fails, it adds anyway.
    private func choose(_ playlist: Playlist, for song: Song) async {
        let existing = (try? await account.client?.playlist(id: playlist.id))?.songs ?? []
        if PlaylistMembership.contains(song, in: existing) {
            sheets.duplicate = SongSheets.Duplicate(song: song, playlist: playlist)
        } else {
            await add(song, to: playlist)
        }
    }

    private func addAll(_ source: BatchSource, to playlist: Playlist) async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            let result = try await BatchActions.addAll(source, to: playlist, client: client)
            if result.added > 0 { await library.refreshPlaylists() }
            toasts.show(result.message(playlist: playlist.name), checkmark: result.added > 0)
        } catch {
            toasts.show("Error adding to playlist: \(error.localizedDescription)")
        }
    }

    private func add(_ song: Song, to playlist: Playlist) async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            try await client.addToPlaylist(id: playlist.id, songIDs: [song.id])
            await library.refreshPlaylists()
            toasts.show("Added \"\(song.title)\" to \(playlist.name)", checkmark: true)
        } catch {
            toasts.show("Error adding to playlist: \(error.localizedDescription)")
        }
    }
}

/// The server's playlists to choose from, each with its cover and song count (the iPhone's sheet, D30).
private struct PlaylistChooser: View {
    let title: String
    let onChoose: (Playlist) -> Void

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [Playlist]?

    var body: some View {
        VStack(spacing: 12) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .padding(.top, 20)
            Group {
                if let playlists, !playlists.isEmpty {
                    List(playlists) { playlist in
                        Button { onChoose(playlist) } label: { row(playlist) }
                            .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                } else if playlists == nil {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    Text("No playlists available").frame(maxHeight: .infinity)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .frame(width: 420, height: 480)
        .task { await load() }
    }

    private func row(_ playlist: Playlist) -> some View {
        HStack(spacing: 12) {
            Group {
                if playlist.coverArt != nil {
                    AlbumArtwork(coverArt: playlist.coverArt, size: 40, cornerRadius: 4)
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.gray.opacity(0.2))
                        .frame(width: 40, height: 40)
                        .overlay { Image(systemName: "music.note.list").foregroundStyle(.gray) }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.system(size: 14)).lineLimit(1)
                Text(PlaylistMembership.countText(playlist.songCount))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
    }

    private func load() async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            playlists = try await client.playlists()
        } catch is CancellationError {
        } catch {
            playlists = []
            toasts.show("Error loading playlists: \(error.localizedDescription)")
        }
    }
}

/// Song Info (C35, D142): the system's grouped rows in a sheet; it opens with the song it was given, then shows
/// the server's answer; offline what it has. "This Mac" where a row would name the device (SongInfoLogic has none).
struct SongInfoView: View {
    let song: Song

    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.dismiss) private var dismiss
    @State private var fresh: Song?

    var body: some View {
        let shown = fresh ?? song
        let downloadedAt = downloads.isDownloaded(shown.id) ? downloads.records.songs[shown.id]?.downloadedAt : nil
        VStack(spacing: 0) {
            Form {
                Section { header(shown) }
                ForEach(SongInfoLogic.groups(for: shown, downloadedAt: downloadedAt), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.rows, id: \.label) { row in
                            LabeledContent(row.label) {
                                Text(row.value)
                                    .multilineTextAlignment(.trailing)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 560)
        .navigationTitle("Song Info")
        .task(id: song.id) { await load() }
    }

    private func header(_ song: Song) -> some View {
        HStack(spacing: 14) {
            AlbumArtwork(coverArt: song.coverArt, size: 64, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.headline)
                    .lineLimit(2)
                    .textSelection(.enabled)
                let artists = song.displayArtists.map(\.name).joined(separator: ", ")
                if !artists.isEmpty {
                    Text(artists)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard let client = account.client, !account.isOffline else { return }
        if let found = try? await client.song(id: song.id), found.id == song.id {
            fresh = found
        }
    }
}

#if DEBUG
/// For `-SystemCheck`: the duplicate question a drop of one song asks.
extension SongSheets {
    var hasDuplicateQuestion: Bool { duplicate != nil }
    func dismissDuplicateQuestion() { duplicate = nil }
}
#endif
