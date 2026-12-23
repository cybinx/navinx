import AppCore
import AppIntents
import CoreSpotlight
import Foundation
import SharedKit
import SubsonicKit

// The library as Siri, Shortcuts and Spotlight see it (C39): albums, artists and playlists, found in
// the saved library first (so it answers offline and at once), then on the server when signed in.
// No entity carries an address: a cover is the cached picture's bytes or nothing (a server's cover
// address holds the login).

nonisolated struct AlbumEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Album"
    static let defaultQuery = AlbumQuery()

    let id: String
    let name: String
    let artist: String?
    /// A small cover for Spotlight, only when indexing.
    var artwork: Data?

    init(id: String, name: String, artist: String?, artwork: Data? = nil) {
        self.id = id
        self.name = name
        self.artist = artist
        self.artwork = artwork
    }

    init(_ album: Album) {
        self.init(id: album.id, name: album.name, artist: album.artist)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(name)",
            subtitle: artist.map { "\($0)" },
            image: artwork.map { DisplayRepresentation.Image(data: $0) }
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let set = defaultAttributeSet
        set.title = name
        set.displayName = name
        set.artist = artist
        set.album = name
        set.thumbnailData = artwork
        return set
    }
}

nonisolated struct ArtistEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Artist"
    static let defaultQuery = ArtistQuery()

    /// One per name: `SubsonicClient.artists()` gives each name of a combined one ("Simon & Garfunkel")
    /// the entry's server ID, so the ID alone would make them one entity and one Spotlight item. A
    /// Shortcut saved before carries the server ID alone, which still finds the artist (`ArtistQuery`).
    let id: String
    /// The server's ID, which the page and the songs are asked by.
    let artistID: String
    let name: String
    var artwork: Data?

    init(artistID: String, name: String, artwork: Data? = nil) {
        id = Self.identifier(artistID: artistID, name: name)
        self.artistID = artistID
        self.name = name
        self.artwork = artwork
    }

    init(_ artist: Artist) {
        self.init(artistID: artist.id, name: artist.name)
    }

    static func identifier(artistID: String, name: String) -> String { "\(artistID)|\(name)" }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", image: artwork.map { DisplayRepresentation.Image(data: $0) })
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let set = defaultAttributeSet
        set.title = name
        set.displayName = name
        set.artist = name
        set.thumbnailData = artwork
        return set
    }
}

// `PlaylistEntity` and its query are `SharedKit`'s (C40): the Playlist widget offers them too; its
// `init(_: Playlist)` is `AppCore`'s.

// MARK: Queries

nonisolated struct AlbumQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
        guard let library = await SavedLibrary.shared.lists() else { return [] }
        let byID = Dictionary(library.albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0].map(AlbumEntity.init) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [AlbumEntity] {
        let saved = await SavedLibrary.shared.lists()?.albums ?? []
        var found = LibraryMatching.rank(saved, name: \.name, matching: string)
        if found.isEmpty, let client = IntentServices.shared?.account.client,
           let result = try? await client.search(string, artistCount: 0, albumCount: 20, songCount: 0) {
            found = LibraryMatching.rank(result.albums, name: \.name, matching: string, keepsUnmatched: true)
        }
        return found.map(AlbumEntity.init)
    }

    /// The albums played most recently, as Home shows them.
    @MainActor
    func suggestedEntities() async throws -> [AlbumEntity] {
        (await SavedLibrary.shared.lists()?.latestAlbums ?? []).prefix(20).map(AlbumEntity.init)
    }
}

nonisolated struct ArtistQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
        guard let library = await SavedLibrary.shared.lists() else { return [] }
        return Self.resolve(identifiers, among: library.artists.map(ArtistEntity.init))
    }

    /// The whole key first; then the server ID alone (a Shortcut saved before the entities had one
    /// per name), or the key's part before its first `|` (the artist renamed since): its first name.
    static func resolve(_ identifiers: [String], among entities: [ArtistEntity]) -> [ArtistEntity] {
        let byKey = Dictionary(entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(entities.map { ($0.artistID, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { identifier in
            byKey[identifier] ?? byID[identifier]
                ?? identifier.split(separator: "|", maxSplits: 1).first.flatMap { byID[String($0)] }
        }
    }

    @MainActor
    func entities(matching string: String) async throws -> [ArtistEntity] {
        let saved = await SavedLibrary.shared.lists()?.artists ?? []
        var found = LibraryMatching.rank(saved, name: \.name, matching: string)
        if found.isEmpty, let client = IntentServices.shared?.account.client,
           let result = try? await client.search(string, artistCount: 20, albumCount: 0, songCount: 0) {
            found = LibraryMatching.rank(result.artists, name: \.name, matching: string, keepsUnmatched: true)
        }
        return found.map(ArtistEntity.init)
    }

    /// The artists of the albums played most recently.
    @MainActor
    func suggestedEntities() async throws -> [ArtistEntity] {
        guard let library = await SavedLibrary.shared.lists() else { return [] }
        return LibraryMatching.recentArtists(library).map(ArtistEntity.init)
    }
}

