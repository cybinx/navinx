import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The playlist menu (the iPhone's `PlaylistOptionsItems`, D47, D48) as a right-click menu: Play, Add all to
/// queue, the batch actions, Favorites, and Rename and Delete where the account may change it.
struct PlaylistMenuItems: View {
    let playlist: Playlist
    var isAdmin = false

    @Environment(PlayerModel.self) private var player
    @Environment(PinnedPlaylistsModel.self) private var favorites
    @Environment(PlaylistSheets.self) private var sheets
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(DownloadModel.self) private var downloads

    var body: some View {
        let isFavorite = favorites.isFavorite(playlist.id)
        let canEdit = DetailLogic.canEdit(playlist, username: account.active?.username, isAdmin: isAdmin)
        Button("Play", systemImage: "play.circle") {
            Task { await player.playPlaylist(playlist, client: account.client, toasts: toasts, downloads: downloads, profile: account.active) }
        }
        Button("Add all to queue", systemImage: "text.badge.plus") {
            Task { await player.addPlaylistToQueue(playlist, client: account.client, toasts: toasts) }
        }
        BatchItems(source: .playlist(playlist))
        Button(
            isFavorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: isFavorite ? "heart.fill" : "heart"
        ) {
            favorites.toggle(playlist.id)
        }
        if canEdit {
            Button("Rename Playlist", systemImage: "pencil") {
                sheets.renaming = PlaylistEdit(playlist: playlist)
            }
            Button("Delete Playlist", systemImage: "trash", role: .destructive) {
                sheets.deleting = PlaylistEdit(playlist: playlist)
            }
        }
    }
}

extension View {
    /// Right-click on a playlist: its menu. It drags onto a playlist, the bar or the queue (M7), except where
    /// it is itself a place to drop (the sidebar).
    func playlistContextMenu(_ playlist: Playlist, draggable: Bool = true) -> some View {
        modifier(PlaylistContextMenu(playlist: playlist))
            .songDrag(draggable ? { DragBoard.drag(.playlist(playlist)) } : nil)
    }

    /// Right-click on an album's card: its batch actions (C48); nothing offline. The card drags onto a playlist,
    /// the bar or the queue (M7).
    func albumContextMenu(_ album: Album) -> some View {
        modifier(AlbumContextMenu(album: album))
            .songDrag { DragBoard.drag(.album(album)) }
    }

    func playlistSheets(_ sheets: PlaylistSheets) -> some View {
        modifier(PlaylistSheetsModifier(sheets: sheets))
    }
}

private struct PlaylistContextMenu: ViewModifier {
    let playlist: Playlist

    @Environment(AccountModel.self) private var account
    @State private var isAdmin = false

    func body(content: Content) -> some View {
        content
            .contextMenu { PlaylistMenuItems(playlist: playlist, isAdmin: isAdmin) }
            .task(id: account.active) {
                guard !DetailLogic.canEdit(playlist, username: account.active?.username, isAdmin: false) else { return }
                isAdmin = await account.isAdmin()
            }
    }
}

private struct AlbumContextMenu: ViewModifier {
    let album: Album

    @Environment(AccountModel.self) private var account

    func body(content: Content) -> some View {
        if account.client != nil {
            content.contextMenu { BatchItems(source: .album(album)) }
        } else {
            content
        }
    }
}

/// The two batch rows (C48): online only, as both ask the server for the songs.
struct BatchItems: View {
    let source: BatchSource

    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(SongSheets.self) private var sheets
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        if account.client != nil {
            Button("Add all to playlist", systemImage: "rectangle.stack.badge.plus") {
                sheets.batchRequest = BatchRequest(source: source)
            }
            if canDownload {
                Button("Download all", systemImage: "arrow.down.circle") {
                    Task { await download() }
                }
            }
        }
    }

    private var canDownload: Bool {
        switch source {
        case .album(let album): downloads.state(of: album.id) == .none && !downloads.isAlbumDownloaded(album)
        case .playlist(let playlist): downloads.state(of: playlist.id) == .none
        }
    }

    private func download() async {
        guard let client = account.client else { return }
        do {
            let count: Int
            switch source {
            case .album(let album):
                let full = try await client.album(id: album.id)
                guard !full.songs.isEmpty else { return }
                count = downloads.download(album: full, songs: full.songs)
            case .playlist(let playlist):
                let full = try await client.playlist(id: playlist.id)
                guard let songs = full.songs, !songs.isEmpty else { return }
                count = downloads.download(playlist: full, songs: songs)
            }
            toasts.show("Queued \(CountText.of(count, "song")) for download…")
        } catch {
            toasts.show("Error loading songs")
        }
    }
}

/// A playlist being renamed or deleted, and what the page showing it does afterwards.
struct PlaylistEdit: Identifiable {
    let id = UUID()
    let playlist: Playlist
    var onDone: ((String) -> Void)?
}

/// The alerts the playlist menus open once they've closed: one for the window.
@Observable
final class PlaylistSheets {
    var isCreating = false
    var renaming: PlaylistEdit?
    var deleting: PlaylistEdit?
}

private struct PlaylistSheetsModifier: ViewModifier {
    let sheets: PlaylistSheets

    @Environment(LibraryModel.self) private var library
    @Environment(PinnedPlaylistsModel.self) private var favorites
    @Environment(ToastCenter.self) private var toasts
    @Environment(DownloadModel.self) private var downloads
    @State private var name = ""

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func body(content: Content) -> some View {
        @Bindable var sheets = sheets
        content
            .environment(sheets)
            .alert("Create playlist", isPresented: $sheets.isCreating) {
                TextField("Playlist Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") { create(trimmedName) }
                    .disabled(trimmedName.isEmpty)
            }
            .alert(
                "Rename Playlist",
                isPresented: Binding(get: { sheets.renaming != nil }, set: { if !$0 { sheets.renaming = nil } }),
                presenting: sheets.renaming
            ) { edit in
                TextField("Playlist Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { rename(edit, to: trimmedName) }
                    .disabled(trimmedName.isEmpty)
            }
            .alert(
                "Delete Playlist",
                isPresented: Binding(get: { sheets.deleting != nil }, set: { if !$0 { sheets.deleting = nil } }),
                presenting: sheets.deleting
            ) { edit in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(edit) }
            } message: { edit in
                Text("Are you sure you want to delete the playlist \"\(edit.playlist.name)\"?")
            }
            .onChange(of: sheets.isCreating) { _, isCreating in
                if isCreating { name = "" }
            }
            .onChange(of: sheets.renaming?.id) {
                if let renaming = sheets.renaming { name = renaming.playlist.name }
            }
    }

    private func create(_ name: String) {
        Task {
            do {
                try await library.createPlaylist(name: name)
            } catch {
                toasts.show("Error creating playlist: \(error.localizedDescription)")
            }
        }
    }

    private func rename(_ edit: PlaylistEdit, to name: String) {
        Task {
            do {
                try await library.renamePlaylist(id: edit.playlist.id, to: name)
                edit.onDone?(name)
            } catch {
                toasts.show("Error renaming playlist: \(error.localizedDescription)")
            }
        }
    }

    /// The page closes, and the message shows, once the server has taken it.
    private func delete(_ edit: PlaylistEdit) {
        Task {
            do {
                try await library.deletePlaylist(id: edit.playlist.id)
                favorites.remove(edit.playlist.id)
                if downloads.records.collections[edit.playlist.id] != nil {
                    downloads.remove(collectionID: edit.playlist.id, leavingSmartSongs: true)
                }
                toasts.show("Playlist \"\(edit.playlist.name)\" deleted")
                edit.onDone?(edit.playlist.name)
            } catch {
                toasts.show("Error deleting playlist: \(error.localizedDescription)")
            }
        }
    }
}

/// What a collection's download button acts on.
enum DownloadTarget {
    case album(Album)
    case playlist(Playlist)

    var id: String {
        switch self {
        case .album(let album): album.id
        case .playlist(let playlist): playlist.id
        }
    }

    var name: String {
        switch self {
        case .album(let album): album.name
        case .playlist(let playlist): playlist.name
        }
    }

    var songs: [Song] {
        switch self {
        case .album(let album): album.songs
        case .playlist(let playlist): playlist.songs ?? []
        }
    }

    var buttonTitle: String {
        switch self {
        case .album: "Download album"
        case .playlist: "Download playlist"
        }
    }
}

/// The three-state download button on the album and playlist pages (the iPhone's): the cloud, the spinner
/// (cancels) and the green check (removes, after asking). Mac: "click" where the iPhone's names say "tap".
struct CollectionDownloadButton: View {
    let target: DownloadTarget

    @Environment(DownloadModel.self) private var downloads
    @Environment(ToastCenter.self) private var toasts
    @State private var asksToRemove = false

    var body: some View {
        let state = downloads.state(of: target.id, songs: target.songs)
        Group {
            if state.isActive {
                Button {
                    downloads.cancel(target.id)
                } label: {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 18, height: 18)
                }
                .help("Downloading — click to cancel")
                .accessibilityLabel("Downloading — click to cancel")
            } else if state == .downloaded {
                Button("Downloaded — click to remove", systemImage: "checkmark.circle.fill") {
                    asksToRemove = true
                }
                .foregroundStyle(Palette.green)
                .help("Downloaded — click to remove")
            } else {
                Button(target.buttonTitle, systemImage: "arrow.down.circle") {
                    download()
                }
                .help(target.buttonTitle)
            }
        }
        .alert("Remove downloads?", isPresented: $asksToRemove) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                downloads.remove(collectionID: target.id, songs: target.songs)
            }
        } message: {
            let count = downloads.downloadedCount(target.songs)
            Text("Remove \(count == 1 ? "" : "all ")\(CountText.of(count, "downloaded song")) from \"\(target.name)\"?")
        }
    }

    private func download() {
        let songs = target.songs
        guard !songs.isEmpty else { return }
        let count = switch target {
        case .album(let album): downloads.download(album: album, songs: songs)
        case .playlist(let playlist): downloads.download(playlist: playlist, songs: songs)
        }
        toasts.show("Queued \(CountText.of(count, "song")) for download…")
    }
}

/// The mark on a downloaded cover: the album's grey arrow, the playlist's green check (the iPhone's).
struct DownloadedCoverBadge: View {
    enum Style { case album, playlist }

    let style: Style

    var body: some View {
        Image(systemName: style == .album ? "arrow.down.circle.fill" : "checkmark.circle.fill")
            .font(.system(size: 19))
            .foregroundStyle(style == .album ? Color.gray : Palette.green)
            .background(Circle().fill(.white).padding(1))
            .padding(6)
            .accessibilityLabel("Downloaded")
    }
}
