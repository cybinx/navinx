import Foundation

/// Reads playlist CSV files, as playlist export sites give them (C75). Columns are found by their
/// header's name, whatever its case, spaces or punctuation ("Track Name", "track_name", "Artist Name(s)"):
/// a title column is required; the artist, album, album artist, length, ISRC, the source's ID and a
/// playlist column are read when there. With a playlist column, rows go to the playlist they name, in
/// order of first appearance; without one, the file's name is the playlist's.
public enum PlaylistCSVReader {
    public enum Failure: Error, Sendable, Hashable {
        /// No header with a title column: not a playlist file.
        case notAPlaylistFile
    }

    /// The header names each field is known by, made plain (letters and digits, lower case), best first.
    static let titleNames = ["trackname", "tracktitle", "songname", "songtitle", "title", "track", "song", "name"]
    static let artistNames = ["artistnames", "artistname", "trackartist", "trackartists", "artists", "artist", "performer"]
    static let albumNames = ["albumname", "albumtitle", "album"]
    static let albumArtistNames = ["albumartistnames", "albumartistname", "albumartist"]
    static let playlistNames = ["playlistname", "playlisttitle", "playlist"]
    static let millisecondNames = ["durationms", "trackdurationms", "lengthms", "durationmilliseconds"]
    static let durationNames = ["duration", "length", "tracklength", "time", "durationseconds"]
    static let isrcNames = ["isrc"]
    static let sourceIDNames = ["trackuri", "spotifyuri", "spotifytrackuri", "spotifyid", "spotifytrackid", "uri"]

    public static func read(_ data: Data, fileName: String) throws -> ImportedLibrary {
        let rows = parse(decode(data))
        guard let header = rows.first else { throw Failure.notAPlaylistFile }
        let plain = header.map(plainName)
        func column(_ names: [String]) -> Int? {
            for name in names { if let index = plain.firstIndex(of: name) { return index } }
            return nil
        }
        guard let title = column(titleNames) else { throw Failure.notAPlaylistFile }
        let artist = column(artistNames)
        let album = column(albumNames)
        let albumArtist = column(albumArtistNames)
        let playlist = column(playlistNames)
        let milliseconds = column(millisecondNames)
        let duration = column(durationNames)
        let isrc = column(isrcNames)
        let sourceID = column(sourceIDNames)

        let stem = (fileName as NSString).deletingPathExtension
        // The file's own name, not the folders it was in (inside a ZIP or a picked folder).
        let shortName = (stem as NSString).lastPathComponent
        let fallbackName = shortName.isEmpty ? "Playlist" : shortName
        var library = ImportedLibrary(source: .playlistFile)
        var order: [String] = []
        var songsByName: [String: [ImportedSong]] = [:]

        for row in rows.dropFirst() {
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            func field(_ index: Int?) -> String? {
                guard let index, index < row.count else { return nil }
                let value = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
            guard let songTitle = field(title) else {
                library.unreadItems += 1
                continue
            }
            let seconds = field(milliseconds).flatMap(Double.init).map { $0 / 1000 } ?? field(duration).flatMap(parseDuration)
            let song = ImportedSong(
                title: songTitle,
                artist: field(artist) ?? "",
                album: field(album),
                albumArtist: field(albumArtist),
                duration: seconds.flatMap { $0 > 0 ? $0 : nil },
                isrc: field(isrc),
                sourceID: field(sourceID)
            )
            let name = field(playlist) ?? fallbackName
            if songsByName[name] == nil { order.append(name) }
            songsByName[name, default: []].append(song)
        }
        library.playlists = order.map { name in
            ImportedPlaylist(id: "csv:\(stem):\(name)", name: name, songs: songsByName[name] ?? [],
                             role: ImportRoles.isLikedSongs(name) ? .favourites : .playlist)
        }
        if library.playlists.isEmpty, library.unreadItems == 0 {
            // A header and nothing under it: still the file's playlist, empty.
            library.playlists = [ImportedPlaylist(id: "csv:\(stem):\(fallbackName)", name: fallbackName, songs: [],
                                                  role: ImportRoles.isLikedSongs(fallbackName) ? .favourites : .playlist)]
        }
        return library
    }

    /// Letters and digits only, lower case: "Artist Name(s)" → "artistnames".
    static func plainName(_ header: String) -> String {
        String(header.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// "245", "245.3", "4:05" or "1:02:03" as seconds.
    static func parseDuration(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part) else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    /// UTF-8 (a byte-order mark dropped), UTF-16 with its mark, else Latin-1 so a file is never refused
    /// for its encoding.
    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// RFC 4180 rows: fields split by the delimiter the header uses most (comma, semicolon or tab),
    /// quoted fields may hold delimiters, line breaks and doubled quotes; lines end in LF, CRLF or CR.
    static func parse(_ text: String) -> [[String]] {
        let scalars = Array(text.unicodeScalars)
        let delimiter = delimiter(in: scalars)
        var rows: [[String]] = []
        var row: [String] = []
        var field = String.UnicodeScalarView()
        var inQuotes = false
        var index = 0
        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
        }
        func endRow() {
            endField()
            rows.append(row)
            row = []
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(scalar)
                }
            } else if scalar == "\"" {
                inQuotes = true
            } else if scalar == delimiter {
                endField()
            } else if scalar == "\r" || scalar == "\n" {
                if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
                endRow()
            } else {
                field.append(scalar)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    /// The delimiter found most often on the first line, outside quotes; a comma when none is.
    private static func delimiter(in scalars: [Unicode.Scalar]) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        for scalar in scalars {
            if scalar == "\"" { inQuotes.toggle() }
            if inQuotes { continue }
            if scalar == "\n" || scalar == "\r" { break }
            if counts[scalar] != nil { counts[scalar]! += 1 }
        }
        let comma = counts[","]!, semicolon = counts[";"]!, tab = counts["\t"]!
        if tab > comma, tab >= semicolon { return "\t" }
        if semicolon > comma { return ";" }
        return ","
    }
}
