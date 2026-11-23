import Foundation

/// Reads the JSON files of Spotify's account-data download (C75). Built from Spotify's description of
/// the download and what is publicly known of its files, **not yet checked against a real download**
/// (`docs/log/C75.md` lists every name assumed):
///
/// - the library file (`YourLibrary.json`): `tracks` (each `artist`, `album`, `track`, `uri`), `albums`
///   (`artist`, `album`, `uri`), `artists` (`name`, `uri`); other keys (shows, episodes, banned) ignored;
/// - the playlist files (`Playlist1.json`, `Playlist2.json`, …): `playlists`, each with a `name` and
///   `items`, each item holding one of `track` (`trackName`, `artistName`, `albumName`, `trackUri`),
///   `episode`, `audiobook` or `localTrack` (`uri`, `spotify:local:artist:album:title:seconds`).
///
/// A file is known by what it holds, not its name, and each field has a few spellings, so a renamed
/// file or key is still read. Anything else in the file is left alone.
public enum SpotifyDataReader {
    /// What the file holds, or nil when it is neither a library nor a playlist file.
    public static func read(_ data: Data, fileName: String) -> ImportedLibrary? {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        var library = ImportedLibrary(source: .spotifyDataDownload)
        var recognised = false

        let object = root as? [String: Any]
        // Playlists: `{"playlists": [...]}`, a bare array of playlists, or one playlist by itself.
        let playlistList = object?["playlists"] as? [Any]
            ?? (root as? [Any]).flatMap { list in list.contains { ($0 as? [String: Any])?["items"] is [Any] } ? list : nil }
            ?? object.flatMap { $0["items"] is [Any] ? [$0] : nil }
        if let playlistList {
            recognised = true
            let stem = (fileName as NSString).deletingPathExtension
            for (index, element) in playlistList.enumerated() {
                guard let playlist = element as? [String: Any] else { continue }
                let name = text(playlist, "name", "title") ?? "Playlist \(index + 1)"
                var songs: [ImportedSong] = []
                for item in playlist["items"] as? [Any] ?? playlist["tracks"] as? [Any] ?? [] {
                    if let song = playlistSong(item) {
                        songs.append(song)
                    } else {
                        library.unreadItems += 1
                    }
                }
                let id = text(playlist, "uri", "id").map { "spotify:\($0)" } ?? "spotify-file:\(stem):\(index)"
                library.playlists.append(ImportedPlaylist(id: id, name: name, songs: songs))
            }
        }

        if let object {
            if let tracks = object["tracks"] as? [Any] ?? object["songs"] as? [Any] {
                recognised = true
                for item in tracks {
                    if let song = (item as? [String: Any]).flatMap(song(in:)) {
                        library.savedSongs.append(song)
                    } else {
                        library.unreadItems += 1
                    }
                }
            }
            if let albums = object["albums"] as? [Any] {
                recognised = true
                for case let album as [String: Any] in albums {
                    guard let title = text(album, "album", "albumName", "name", "title") else { continue }
                    library.albums.append(ImportedAlbum(
                        title: title,
                        artist: artistText(album) ?? "",
                        sourceID: text(album, "uri", "albumUri")
                    ))
                }
            }
            if let artists = object["artists"] as? [Any] {
                recognised = true
                for element in artists {
                    if let name = element as? String, !name.isEmpty {
                        library.artists.append(ImportedArtist(name: name))
                    } else if let artist = element as? [String: Any], let name = text(artist, "name", "artist", "artistName") {
                        library.artists.append(ImportedArtist(name: name, sourceID: text(artist, "uri", "artistUri")))
                    }
                }
            }
        }
        return recognised ? library : nil
    }

    /// A playlist's item: its `track`, a local file's name parts, or nil for an episode, an audiobook
    /// or an item with no title.
    private static func playlistSong(_ item: Any) -> ImportedSong? {
        guard let item = item as? [String: Any] else { return nil }
        if let track = item["track"] as? [String: Any] { return song(in: track) }
        if let local = item["localTrack"] as? [String: Any] { return localSong(local) }
        // An item that is the track itself.
        if item["episode"] == nil || item["episode"] is NSNull, item["audiobook"] == nil || item["audiobook"] is NSNull {
            return song(in: item)
        }
        return nil
    }

    /// One song's fields, under any of their known spellings.
    static func song(in fields: [String: Any]) -> ImportedSong? {
        guard let title = text(fields, "trackName", "track", "title", "name", "songName") else { return nil }
        let seconds = number(fields, "durationMs", "duration_ms").map { $0 / 1000 }
            ?? number(fields, "duration", "durationSeconds")
        return ImportedSong(
            title: title,
            artist: artistText(fields) ?? "",
            album: text(fields, "albumName", "album"),
            albumArtist: text(fields, "albumArtistName", "albumArtist"),
            duration: seconds.flatMap { $0 > 0 ? $0 : nil },
            isrc: text(fields, "isrc", "ISRC"),
            sourceID: text(fields, "trackUri", "uri", "spotifyUri")
        )
    }

    /// `spotify:local:<artist>:<album>:<title>:<seconds>`, each part URL-encoded with `+` for spaces.
    static func localSong(_ fields: [String: Any]) -> ImportedSong? {
        if let named = song(in: fields) { return named }
        guard let uri = text(fields, "uri", "trackUri"), uri.hasPrefix("spotify:local:") else { return nil }
        let parts = uri.dropFirst("spotify:local:".count).split(separator: ":", omittingEmptySubsequences: false).map { part in
            String(part).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(part)
        }
        guard parts.count >= 3, !parts[2].isEmpty else { return nil }
        return ImportedSong(
            title: parts[2],
            artist: parts[0],
            album: parts[1].isEmpty ? nil : parts[1],
            duration: parts.count > 3 ? Double(parts[3]).flatMap { $0 > 0 ? $0 : nil } : nil,
            sourceID: uri
        )
    }

    /// The artist, as a string or a list of names (or of `{"name": …}`), joined with ", ".
    private static func artistText(_ fields: [String: Any]) -> String? {
        for key in ["artistName", "artist", "artists", "artistNames"] {
            if let name = fields[key] as? String {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let list = fields[key] as? [Any] {
                let names = list.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) }
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !names.isEmpty { return names.joined(separator: ", ") }
            }
        }
        return nil
    }

    /// The first non-empty string under one of `keys`.
    private static func text(_ fields: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let value = fields[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func number(_ fields: [String: Any], _ keys: String...) -> Double? {
        for key in keys {
            if let value = fields[key] as? NSNumber { return value.doubleValue }
            if let value = fields[key] as? String, let parsed = Double(value) { return parsed }
        }
        return nil
    }
}
