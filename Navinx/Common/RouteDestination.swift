import ImportKit
import SubsonicKit
import SwiftUI

/// Where a tab's stack can go.
enum LibraryRoute: Hashable {
    case album(Album), artist(Artist), playlist(Playlist)
    case favorites, downloads, addServer, settings
    case history, latestReleases, playlistDownloads
    /// The import (C75): its ways in, Apple Music's page, what a reading found, and what it couldn't find.
    case importMusic, importAppleMusic, importResult(ImportedLibrary), missingMusic
    /// The import's Spotify sign-in: the own-key page and the reading.
    case importSpotify(SpotifyImportRoute)
    /// The Admin tab's people, devices and history (C115).
    case adminPerson(AdminPersonRoute), adminDevice(AdminDeviceRoute), adminHistory(AdminDevicesModel)
}

/// The page for a route: in whichever tab's stack it was pushed, or over the tabs (Settings and the pages
/// that belong to it, C78).
struct RouteDestination: View {
    let route: LibraryRoute
    /// On the stack over the tabs (`OverTabsPage`), with no tab bar or mini-player under it to keep clear of.
    var overTabs = false

    var body: some View {
        if overTabs {
            destination
        } else {
            // A page pushed on a tab unfolds the tab bar when it's scrolled back to its top too.
            destination.keepsBottomRoom().expandsTabBarAtTop().shrinksTabBarBesidePlayer()
        }
    }

    @ViewBuilder
    private var destination: some View {
        switch route {
        case .album(let album): AlbumView(albumID: album.id)
        case .artist(let artist): ArtistView(artistID: artist.id)
        case .playlist(let playlist): PlaylistView(seed: playlist)
        case .favorites: FavoritesView()
        case .history: SongCollectionView()
        case .latestReleases: AlbumCollectionView()
        case .downloads: DownloadsView()
        case .playlistDownloads: PlaylistDownloadsView()
        case .importMusic: ImportMusicPage()
        case .importAppleMusic: AppleMusicImportPage()
        case .importSpotify(let route): route.page
        case .importResult(let library): ImportResultPage(library: library)
        case .missingMusic: MissingMusicPage()
        case .adminPerson(let route): AdminPersonPage(route: route)
        case .adminDevice(let route): AdminDevicePage(route: route)
        case .adminHistory(let model): AdminHistoryPage(model: model)
        case .settings: SettingsView()
        case .addServer: AddServerView()
        }
    }
}

extension Artist {
    /// Flutter's artist artwork: its cover, its image URL, else the server's `ar-` ID.
    var artworkReference: String? {
        coverArt ?? artistImageURL ?? (id.isEmpty ? nil : "ar-\(id)")
    }
}
