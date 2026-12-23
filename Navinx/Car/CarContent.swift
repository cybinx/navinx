import SharedKit
import UIKit

// The car's two layers (C71). The content knows Navinx and nothing of CarPlay: it builds pages as plain
// values and plays what was tapped. The screens know CarPlay and nothing of Navinx's models: they ask for
// a page, draw it with Apple's templates and send back what was tapped. This file is the line between
// them: no `import CarPlay` here, and a change to it is the coordinator's to allow.

/// What the car can show right now.
nonisolated enum CarState: Hashable, Sendable {
    /// Signed in: the tabs. Offline, the pages hold what is downloaded.
    case ready(isOnline: Bool)
    /// Signing in or reaching the server; nothing to show yet.
    case connecting
    /// No account, or a device still waiting for approval: only the phone can fix it.
    case signedOut
    /// Before the phone's first unlock since it started: the Keychain can't be read.
    case locked
    /// The server can't be reached and nothing is downloaded.
    case unreachable
}

/// The car's limits, as it reported them, and how many more screens may open under this one.
nonisolated struct CarLimits: Hashable, Sendable {
    /// Rows across all sections (`CPListTemplate.maximumItemCount` in this car).
    var items: Int
    /// Sections (`CPListTemplate.maximumSectionCount` in this car).
    var sections: Int
    /// Screens that may still be pushed on top of the one being built; 0: a row that would open plays instead.
    var screensLeft: Int

    /// The limits for a screen opened from this one.
    var deeper: CarLimits { CarLimits(items: items, sections: sections, screensLeft: max(screensLeft - 1, 0)) }
}

nonisolated struct CarTab: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    /// An SF Symbol name.
    var symbol: String
    var destination: CarDestination
}

/// Where a row leads. Hashable, so a screen can be asked for again.
nonisolated enum CarDestination: Hashable, Sendable {
    case home, new, playlists, library
    /// One of New's sections, by its title.
    case newSection(String)
    /// `letter` nil: the whole list (or its A–Z step when it is longer than the car allows); else that letter's.
    case albums(letter: String?)
    case artists(letter: String?)
    case favorites, downloads
    case album(id: String), artist(id: String), playlist(id: String)
    case queue
}

nonisolated struct CarPage: Hashable, Sendable {
    var title: String
    var sections: [CarSection]
    /// Shown when no section has a row (the app's own text where it has one).
    var emptyText: String? = nil
    /// It couldn't be loaded (no answer): `emptyText` says so, and it never takes the place of rows already
    /// on screen (N109).
    var isFailure = false

    var hasRows: Bool { sections.contains { !$0.rows.isEmpty } }
}

nonisolated struct CarSection: Hashable, Sendable {
    var title: String? = nil
    var rows: [CarRow]
}

nonisolated struct CarRow: Identifiable, Hashable, Sendable {
    /// Unique within its page.
    var id: String
    var title: String
    var subtitle: String? = nil
    /// The row's cover; nil for rows drawn with `symbol` ("Play", "Shuffle", "Liked Songs").
    var cover: CarCover? = nil
    /// An SF Symbol name for rows with no cover.
    var symbol: String? = nil
    var action: CarAction
    /// The car marks it as playing.
    var isCurrentSong = false
    /// The song a song's row plays, so its playing mark can follow the music without the page being asked
    /// for again (N109); nil for rows that aren't a song's, and for Up Next's, which marks a place.
    var songID: String? = nil
}

/// A cover the content can turn into an image (`CarContent.cover(_:pixels:)`): the server's cover-art id.
nonisolated struct CarCover: Hashable, Sendable {
    var id: String
}

nonisolated enum CarAction: Hashable, Sendable {
    case open(CarDestination)
    case play(CarPlayCommand)
}

/// What a tap plays. `songs` names the page's own list, so "from this song on" needs no second fetch.
nonisolated enum CarPlayCommand: Hashable, Sendable {
    /// SharedKit's: album, artist, playlist, favorites, library, resume (as Siri's).
    case request(PlayRequest)
    /// The list the page for `of` showed, from the row at `startAt` (an index into that list's songs).
    case songs(of: CarDestination, startAt: Int)
    /// Jump to that place in the queue.
    case queue(index: Int)
    /// Now Playing's heart.
    case toggleFavorite
    /// Now Playing's shuffle button: as the phone's.
    case toggleShuffle
    /// Now Playing's repeat button: the next mode, as the phone's.
    case cycleRepeat
}

/// What changed; the screens ask again for what they show.
nonisolated enum CarChange: Hashable, Sendable {
    /// `CarContent.state` changed: the root is built again (the tabs, or the state's line).
    case state
    /// The library, the downloads or online/offline changed: the visible pages are filled again in place.
    case library
    /// The queue changed: a visible Up Next page is filled again.
    case queue
    /// The playing song or its heart changed: the playing marks and Now Playing's heart. Only Up Next,
    /// a page with no row, and Liked Songs (for the heart) are asked for again (`CarScreenRules.refills`).
    case song
}

/// The content the car's screens draw (`CarContentHost.live`).
@MainActor
protocol CarContent: AnyObject {
    var state: CarState { get }
    func tabs() -> [CarTab]
    /// The page, already cut to `limits` by the content (it knows which rows matter).
    func page(_ destination: CarDestination, limits: CarLimits) async -> CarPage
    /// Plays (or likes) it; the answer when it can't is the one Siri gives.
    func perform(_ command: CarPlayCommand) async throws(IntentAnswer)
    func cover(_ cover: CarCover, pixels: Int) async -> UIImage?
    var isCurrentSongFavorite: Bool { get }
    /// The playing song, as the rows' `songID`.
    var currentSongID: String? { get }
    /// The playing song's album, for Now Playing's album line; nil when it has none or it can't be opened
    /// now (offline with none of its songs downloaded).
    var currentSongAlbum: CarDestination? { get }
    /// A new stream for each caller (each connection of the car), finished when the caller stops iterating.
    func changes() -> AsyncStream<CarChange>
}
