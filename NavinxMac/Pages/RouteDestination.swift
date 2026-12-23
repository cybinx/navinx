import AppCore
import SubsonicKit
import SwiftUI

/// A sidebar item's own page, at the root of the window's stack.
struct SidebarPage: View {
    let item: SidebarItem
    @Binding var searchText: String
    /// Return in the toolbar's search field, counted.
    var searchSubmits = 0

    @Environment(LibraryModel.self) private var library

    var body: some View {
        switch item {
        case .home: HomePage()
        case .new: NewPage()
        case .hub: ServerTabPage()
        case .search: SearchPage(text: $searchText, submits: searchSubmits)
        case .albums: AlbumsPage()
        case .artists: ArtistsPage()
        case .songs: SongsPage()
        case .liked: FavoritesPage()
        case .downloaded: DownloadsPage()
        case .allPlaylists: PlaylistsPage()
        case .playlist(let id):
            PlaylistPage(seed: library.playlists.first { $0.id == id } ?? Playlist(id: id, name: ""))
        }
    }
}

/// The page for a pushed route (the iPhone's `RouteDestination`). The Admin's pages are pushed in Settings' Admin
/// pane (`AdminPane`); Settings and Add Server are the Mac's own window and sheet.
struct RouteDestination: View {
    let route: LibraryRoute

    var body: some View {
        switch route {
        case .album(let album): AlbumPage(albumID: album.id)
        case .artist(let artist): ArtistPage(artistID: artist.id)
        case .playlist(let playlist): PlaylistPage(seed: playlist)
        case .favorites: FavoritesPage()
        case .history: HistoryPage()
        case .latestReleases: NewReleasesPage()
        case .downloads: DownloadsPage()
        case .playlistDownloads: PlaylistDownloadsPage()
        case .missingMusic: MissingMusicPage()
        case .importMusic: ImportMusicPage()
        case .importAppleMusic: AppleMusicImportPage()
        case .importSpotify(let route): route.page
        case .importResult(let library): ImportResultPage(library: library)
        case .adminPerson, .adminDevice, .adminHistory, .settings, .addServer:
            PlaceholderPage(title: "")
        }
    }
}
