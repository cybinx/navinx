import AppCore
import SubsonicKit
import SwiftUI

/// The two rows, in the album and playlist pages' ⋯ menus, the library's playlist options and a
/// long press on an album or playlist card. Online only: both ask the server for the songs.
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

    /// Not while it's downloading or already here (its page's cloud button cancels and removes).
    private var canDownload: Bool {
        switch source {
        case .album(let album): downloads.state(of: album.id) == .none && !downloads.isAlbumDownloaded(album)
        case .playlist(let playlist): downloads.state(of: playlist.id) == .none
        }
    }

    /// As the page's cloud button, with the songs asked of the server first (a card has none). An
    /// empty album or playlist does nothing.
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

extension View {
    /// A long press on an album's card: its batch actions (C48). Nothing offline.
    func albumContextMenu(_ album: Album) -> some View {
        modifier(AlbumContextMenu(album: album))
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
