import AppCore
import AppKit
import Combine
import HubKit
import SubsonicKit
import SwiftUI

/// The window's sidebar (M3): the iPhone's tabs in their order (Home, New, the server's tab when it sends one,
/// Search), the Library (the three browse lists, then the iPhone Library's Liked Songs and Downloaded Songs), and
/// the account's playlists in the playlists' sort (the iPhone Library's setting, Recently played by default, D385).
struct Sidebar: View {
    @Binding var selection: SidebarItem
    @Environment(LibraryModel.self) private var library
    @Environment(HubModel.self) private var hub
    @Environment(DownloadModel.self) private var downloads
    @Environment(AccountModel.self) private var account
    /// The playlists' rows, built off the main actor once per change, as the iPhone's Library builds them.
    @State private var playlists: [LibraryEntry] = []
    /// The All Playlists page's sort (D385).
    @AppStorage(LibrarySort.storageKey) private var sort: LibrarySort = .recentlyPlayed
    /// This Mac's playlist plays for the account, read again as each is recorded (the sidebar never "shows again").
    @State private var plays: [String: Date] = [:]

    private var source: LibraryEntries.Source {
        LibraryEntries.Source(
            playlists: library.playlists, downloadedCount: downloads.downloadedIDs.count, plays: sort == .recentlyPlayed ? plays : [:]
        )
    }

    private struct Inputs: Equatable {
        let sort: LibrarySort
        let source: LibraryEntries.Source
    }

    var body: some View {
        List(selection: Binding<SidebarItem?>(get: { selection }, set: { if let item = $0 { selection = item } })) {
            Section {
                row(.home, "Home", "music.note.house")
                row(.new, "New", "square.grid.2x2")
                if let tab = hub.tab {
                    row(.hub, tab.title, Self.symbol(tab.symbol))
                }
                row(.search, "Search", "magnifyingglass")
            }
            Section("Library") {
                row(.albums, "Albums", "square.stack")
                row(.artists, "Artists", "music.mic")
                row(.songs, "Songs", "music.note")
                row(.liked, "Liked Songs", "heart")
                    .foregroundStyle(LibraryEntries.isGreyed(.heartedSongs, isOffline: account.isOffline) ? .secondary : .primary)
                row(.downloaded, "Downloaded Songs", "arrow.down.circle")
            }
            Section("Playlists") {
                // Apple Music's first row of the section: the iPhone Library's playlists page.
                row(.allPlaylists, "All Playlists", "list.bullet.rectangle")
                ForEach(playlists) { entry in
                    if case .playlist(let playlist) = entry.kind {
                        row(.playlist(playlist.id), playlist.name, "music.note.list")
                            .playlistContextMenu(playlist, draggable: false)
                            // Songs, albums and playlists dropped here are added (M7).
                            .playlistDropTarget(playlist)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .task(id: Inputs(sort: sort, source: source)) {
            let inputs = Inputs(sort: sort, source: source)
            let built = await LibraryEntries.buildInBackground(sort: inputs.sort, source: inputs.source)
            if !Task.isCancelled { playlists = built }
        }
        .task(id: account.active?.accountKey.mark) { loadPlays() }
        .onReceive(NotificationCenter.default.publisher(for: PlaylistPlays.changed).receive(on: DispatchQueue.main)) { _ in loadPlays() }
    }

    private func loadPlays() {
        let played = PlaylistPlays.dates(account: account.active?.accountKey.mark)
        if played != plays { plays = played }
    }

    private func row(_ item: SidebarItem, _ title: String, _ systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .lineLimit(1)
            .tag(item)
    }

    /// The server's SF Symbol, or the iPhone's fallback where this system lacks it.
    static func symbol(_ name: String) -> String {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? "circle.grid.2x2" : name
    }
}
