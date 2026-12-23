import AppCore
import CoreTransferable
import PlaybackKit
import SubsonicKit
import SwiftUI
import UniformTypeIdentifiers

// Drag and drop inside the app (M7, D327; the owner's first-version extra, D311): songs (one or the selection),
// albums and playlists dragged onto a sidebar playlist (added, with the iPhone's duplicate rules), onto the player
// bar (Play Next) or between the queue's rows (put in there; into "Next in Queue" they're queued, N88). Dragging
// songs out of the app as files is an open owner decision (not built). Artists aren't dragged: adding "an artist"
// to a playlist or the queue has no one clear meaning.

/// What's being dragged.
enum DraggedItems {
    case songs([Song])
    case album(Album)
    case playlist(Playlist)
}

/// The drag's payload: a token for what's dragged, which stays in the app's memory (`DragBoard`). Only Navinx's own
/// windows take it; other apps see a type they don't know.
nonisolated struct NavinxDrag: Codable, Transferable, Sendable {
    let token: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .navinxItems)
    }
}

extension UTType {
    /// Declared in `Config/NavinxMac-Info.plist` (`UTExportedTypeDeclarations`).
    nonisolated static let navinxItems = UTType(exportedAs: "com.cybinx.navinx.app.items")
}

/// The dragged items by token; the last few drags only.
@MainActor
enum DragBoard {
    private static var items: [(token: UUID, items: DraggedItems)] = []

    static func drag(_ dragged: DraggedItems) -> NavinxDrag {
        let token = UUID()
        items.append((token, dragged))
        if items.count > 8 { items.removeFirst(items.count - 8) }
        return NavinxDrag(token: token)
    }

    static func items(for drags: [NavinxDrag]) -> [DraggedItems] {
        drags.compactMap { drag in items.first { $0.token == drag.token }?.items }
    }
}

/// What a drop does.
@MainActor
enum SongDrops {
    /// Onto a playlist: one song with the song menu's duplicate question; several songs, an album or a playlist
    /// all at once, skipping the songs the playlist has (Add all's rule, D166), with Add all's message.
    static func drop(
        _ dropped: [DraggedItems], onto playlist: Playlist,
        sheets: SongSheets, account: AccountModel, library: LibraryModel, toasts: ToastCenter
    ) async {
        for items in dropped {
            switch items {
            case .songs(let songs) where songs.count == 1:
                sheets.add(songs[0], to: playlist)
            case .songs(let songs):
                await add(songs, to: playlist, account: account, library: library, toasts: toasts)
            case .album(let album):
                await addAll(.album(album), to: playlist, account: account, library: library, toasts: toasts)
            case .playlist(let source):
                guard source.id != playlist.id else { continue }
                await addAll(.playlist(source), to: playlist, account: account, library: library, toasts: toasts)
            }
        }
    }

    /// Several songs onto a playlist at its end, the ones it has left out. If the playlist can't be read, nothing
    /// is added (adding blind would double its songs).
    static func add(_ songs: [Song], to playlist: Playlist, account: AccountModel, library: LibraryModel, toasts: ToastCenter) async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            let existing = try await client.playlist(id: playlist.id).songs ?? []
            let missing = PlaylistMembership.missing(songs, from: existing)
            if !missing.isEmpty {
                try await client.addToPlaylist(id: playlist.id, songIDs: missing.map(\.id))
                await library.refreshPlaylists()
            }
            let result = BatchAddResult(added: missing.count, skipped: songs.count - missing.count)
            toasts.show(result.message(playlist: playlist.name), checkmark: result.added > 0)
        } catch {
            toasts.show("Error adding to playlist: \(error.localizedDescription)")
        }
    }

    private static func addAll(_ source: BatchSource, to playlist: Playlist, account: AccountModel, library: LibraryModel, toasts: ToastCenter) async {
        do {
            guard let client = account.client else { throw SubsonicError.network }
            let result = try await BatchActions.addAll(source, to: playlist, client: client)
            if result.added > 0 { await library.refreshPlaylists() }
            toasts.show(result.message(playlist: playlist.name), checkmark: result.added > 0)
        } catch {
            toasts.show("Error adding to playlist: \(error.localizedDescription)")
        }
    }

    /// The songs of what was dropped, in order: an album's or playlist's from the server (as Add all asks them).
    static func songs(of dropped: [DraggedItems], account: AccountModel, toasts: ToastCenter) async -> [Song] {
        var songs: [Song] = []
        for items in dropped {
            switch items {
            case .songs(let some):
                songs += some
            case .album(let album):
                guard let client = account.client, let found = try? await BatchSource.album(album).songs(client: client) else {
                    toasts.show("Error loading songs")
                    continue
                }
                songs += found
            case .playlist(let playlist):
                guard let client = account.client, let found = try? await BatchSource.playlist(playlist).songs(client: client) else {
                    toasts.show("Error loading songs")
                    continue
                }
                songs += found
            }
        }
        return songs
    }

    /// Onto the player bar: Play Next.
    static func playNext(_ dropped: [DraggedItems], player: PlayerModel, account: AccountModel, toasts: ToastCenter) async {
        let songs = await songs(of: dropped, account: account, toasts: toasts)
        player.queueUpNext(songs)
    }

    /// Between the queue's rows: there, before the song now at `index`. `queued`: into "Next in Queue" or just
    /// under the playing song (N88, D364), so they join the user's queue and stay with its other songs; elsewhere
    /// they're the list's at that place.
    static func insert(
        _ dropped: [DraggedItems], at index: Int, queued: Bool = false,
        player: PlayerModel, account: AccountModel, toasts: ToastCenter
    ) async {
        let songs = await songs(of: dropped, account: account, toasts: toasts)
        player.queueUp(songs, at: index, queued: queued)
    }
}

// MARK: The lists' side

/// A song list's drag (set by `songListActions`): a row of the selection drags the whole selection, any other
/// row itself.
struct SongDragSource {
    let payload: (Song) -> NavinxDrag
}

extension EnvironmentValues {
    @Entry var songDragSource: SongDragSource?
}

extension View {
    /// Drops of songs, albums and playlists onto a playlist (a sidebar row).
    func playlistDropTarget(_ playlist: Playlist) -> some View {
        modifier(PlaylistDropTarget(playlist: playlist))
    }
}

private struct PlaylistDropTarget: ViewModifier {
    let playlist: Playlist

    @Environment(SongSheets.self) private var sheets
    @Environment(AccountModel.self) private var account
    @Environment(LibraryModel.self) private var library
    @Environment(ToastCenter.self) private var toasts

    func body(content: Content) -> some View {
        content.dropDestination(for: NavinxDrag.self) { drags, _ in
            let dropped = DragBoard.items(for: drags)
            guard !dropped.isEmpty else { return false }
            Task { await SongDrops.drop(dropped, onto: playlist, sheets: sheets, account: account, library: library, toasts: toasts) }
            return true
        }
    }
}
