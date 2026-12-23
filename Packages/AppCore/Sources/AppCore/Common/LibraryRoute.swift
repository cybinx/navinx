import HubKit
import ImportKit
import SubsonicKit

/// Where a tab's stack can go.
public enum LibraryRoute: Hashable {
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
