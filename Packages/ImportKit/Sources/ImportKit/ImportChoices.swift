import Foundation

/// The four kinds of things an import brings.
public enum ImportKind: String, Sendable, Hashable, Codable, CaseIterable {
    case playlists, savedSongs, albums, artists
}

/// What the user chose to bring: each kind on or off, each playlist, album and artist in or out, and
/// which playlists go to favourites instead of being made. Leaving something out deletes nothing
/// anywhere: it just isn't brought.
public struct ImportSelection: Sendable, Hashable {
    public var kinds: Set<ImportKind>
    public var leftOutPlaylists: Set<String> = []
    public var leftOutAlbums: Set<ImportedAlbum> = []
    public var leftOutArtists: Set<ImportedArtist> = []
    /// Playlists whose songs are added to favourites (with the liked songs) instead of being made. They
    /// follow the liked songs' switch, not the playlists'.
    public var favouritePlaylists: Set<String> = []

    /// What the library holds, as it starts: everything in, except the kinds that start off, the
    /// playlists that start off (Apple Music's library songs), and the favourites' playlists marked so.
    public init(everythingIn library: ImportedLibrary) {
        var kinds = Set<ImportKind>()
        if library.playlists.contains(where: { $0.role == .playlist }) { kinds.insert(.playlists) }
        if !library.savedSongs.isEmpty || library.playlists.contains(where: { $0.role == .favourites }) {
            kinds.insert(.savedSongs)
        }
        if !library.albums.isEmpty { kinds.insert(.albums) }
        if !library.artists.isEmpty { kinds.insert(.artists) }
        self.kinds = kinds.subtracting(library.kindsOffAtStart)
        favouritePlaylists = Set(library.playlists.filter { $0.role == .favourites }.map(\.id))
        leftOutPlaylists = Set(library.playlists.filter { $0.role == .librarySongs }.map(\.id))
    }

    public init(kinds: Set<ImportKind>) {
        self.kinds = kinds
    }

    /// Marks a playlist to be added to favourites instead of made (or made again). Marking it switches
    /// the liked songs on, so it isn't dropped by a switch the user didn't touch.
    public mutating func setFavourites(_ playlistID: String, _ on: Bool) {
        if on {
            favouritePlaylists.insert(playlistID)
            leftOutPlaylists.remove(playlistID)
            kinds.insert(.savedSongs)
        } else {
            favouritePlaylists.remove(playlistID)
        }
    }

    /// The playlists to make: the chosen ones not added to favourites. Apple Music's library songs
    /// follow their own switch (in or out), not the playlists'.
    public func playlists(in library: ImportedLibrary) -> [ImportedPlaylist] {
        library.playlists.filter { playlist in
            guard !favouritePlaylists.contains(playlist.id), !leftOutPlaylists.contains(playlist.id) else { return false }
            return playlist.role == .librarySongs || kinds.contains(.playlists)
        }
    }

    /// The songs to favourite: the liked songs and the playlists marked as favourites, each song once.
    public func savedSongs(in library: ImportedLibrary) -> [ImportedSong] {
        guard kinds.contains(.savedSongs) else { return [] }
        let marked = library.playlists.filter { favouritePlaylists.contains($0.id) }.flatMap(\.songs)
        return MatchWork(songs: library.savedSongs + marked).songs
    }

    public func albums(in library: ImportedLibrary) -> [ImportedAlbum] {
        kinds.contains(.albums) ? library.albums.filter { !leftOutAlbums.contains($0) } : []
    }

    public func artists(in library: ImportedLibrary) -> [ImportedArtist] {
        kinds.contains(.artists) ? library.artists.filter { !leftOutArtists.contains($0) } : []
    }

    /// Each distinct chosen item, for the matching.
    public func work(in library: ImportedLibrary) -> MatchWork {
        MatchWork(
            songs: playlists(in: library).flatMap(\.songs) + savedSongs(in: library),
            albums: albums(in: library),
            artists: artists(in: library)
        )
    }

    public func isEmpty(in library: ImportedLibrary) -> Bool { work(in: library).count == 0 }
}

/// A close match the user answers.
public enum CloseItem: Sendable, Hashable {
    case song(ImportedSong), album(ImportedAlbum), artist(ImportedArtist)
}

/// A part of the import that the Missing step asks about: a playlist (by its ID in the source), or the
/// liked songs, the albums or the artists as one group each.
public enum ImportGroup: Sendable, Hashable {
    case playlist(String), savedSongs, albums, artists
}

/// What to do with a part that has missing music (the owner's rule: nothing is left out without the
/// user saying so, D254, D255). There is no default: each such part waits for one of these.
public enum MissingChoice: String, Sendable, Hashable, Codable, CaseIterable {
    /// Made now with what is on the server, in order; the rest kept on the Missing Music list.
    case importNow
    /// Not made until all of it is there; kept on the list.
    case wait
    /// Not imported, not remembered: the user's "it's OK to miss these".
    case leaveOut
}

/// Which source a same-name playlist's new name says.
public extension ImportSource {
    /// "Spotify" or "Apple Music": playlist files are Spotify's exports.
    var shownName: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotifyDataDownload, .playlistFile, .spotifyAccount: "Spotify"
        }
    }
}

/// The same-name rule (D132 (2)): a playlist the user already owns keeps its name, the new one gets
/// "<name> (Spotify)" or "<name> (Apple Music)", then "(Spotify 2)" and on if that is taken too.
public enum ImportNaming {
    public static func name(for name: String, source: ImportSource, taken: Set<String>) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Imported Playlist" : trimmed
        guard taken.contains(key(base)) else { return base }
        var candidate = "\(base) (\(source.shownName))"
        var number = 2
        while taken.contains(key(candidate)) {
            candidate = "\(base) (\(source.shownName) \(number))"
            number += 1
        }
        return candidate
    }

    /// Names are the same when they read the same, whatever their case.
    public static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
