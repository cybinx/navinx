import Foundation
import ImportKit

// Moved from the iPhone's `MissingMusicPage.swift` in M4: Missing Music's rows and counts, and the joined lists'
// words, for the iPhone's and the Mac's pages (and the Library's bar).

/// The list's rows: one per song, album or artist (however many places it belongs to), by artist.
public enum MissingRows {
    public struct Row: Identifiable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let entryIDs: [UUID]
    }

    public struct Section {
        public let artist: String
        public let rows: [Row]
    }

    public static func sections(_ list: MissingList) -> [Section] {
        struct Gathered {
            var artist: String
            var title: String
            var album: String?
            var kind: MissingGroup.Kind
            var belongs: [String] = []
            var entryIDs: [UUID] = []
        }
        var gathered: [String: Gathered] = [:]
        var order: [String] = []
        for group in list.groups {
            let belongs = group.kind == .playlist ? group.name : groupTitle(group)
            for entry in group.missing {
                let kind: MissingGroup.Kind = group.kind == .playlist ? .savedSongs : group.kind
                let artist = group.kind == .artists ? entry.title : entry.artist
                let key = "\(kind.rawValue)\u{0}\(artist.lowercased())\u{0}\(entry.title.lowercased())\u{0}\((entry.album ?? "").lowercased())"
                if gathered[key] == nil {
                    gathered[key] = Gathered(artist: artist, title: entry.title, album: entry.album, kind: kind)
                    order.append(key)
                }
                if !(gathered[key]!.belongs.contains(belongs)) { gathered[key]!.belongs.append(belongs) }
                gathered[key]!.entryIDs.append(entry.id)
            }
        }
        let byArtist = Dictionary(grouping: order.compactMap { key in gathered[key].map { (key, $0) } }) { item in
            item.1.artist.isEmpty ? "Unknown Artist" : item.1.artist
        }
        return byArtist.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { artist in
            let rows = byArtist[artist]!.sorted { first, second in
                let a = (first.1.album ?? "", first.1.title), b = (second.1.album ?? "", second.1.title)
                if a.0 != b.0 { return a.0.localizedStandardCompare(b.0) == .orderedAscending }
                return a.1.localizedStandardCompare(b.1) == .orderedAscending
            }.map { key, item in
                let what: String
                switch item.kind {
                case .albums: what = "Album"
                case .artists: what = "Artist"
                case .playlist, .savedSongs: what = item.album ?? ""
                }
                let subtitle = [what, "In " + ImportWords.join(item.belongs)].filter { !$0.isEmpty }.joined(separator: " · ")
                return Row(id: key, title: item.kind == .artists ? "All of their music" : item.title, subtitle: subtitle, entryIDs: item.entryIDs)
            }
            return Section(artist: artist, rows: rows)
        }
    }

    /// The distinct songs, albums and artists still missing.
    public static func counts(_ list: MissingList) -> (songs: Int, albums: Int, artists: Int) {
        var songs = Set<String>(), albums = Set<String>(), artists = Set<String>()
        for group in list.groups {
            for entry in group.missing {
                let key = "\(entry.artist.lowercased())\u{0}\(entry.title.lowercased())\u{0}\((entry.album ?? "").lowercased())"
                switch group.kind {
                case .playlist, .savedSongs: songs.insert(key)
                case .albums: albums.insert(key)
                case .artists: artists.insert(key)
                }
            }
        }
        return (songs.count, albums.count, artists.count)
    }

    public static func groupTitle(_ group: MissingGroup) -> String {
        switch group.kind {
        case .playlist: group.name
        case .savedSongs: ImportReview.likedTitle(group.source)
        case .albums: "Albums"
        case .artists: "Artists"
        }
    }
}

public enum ImportWords {
    /// "a", "a and b", "a, b and c".
    public static func join(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

// Moved from the iPhone's `ImportFlowView.swift` in M4: a close match's reason in the app's words.

extension MatchReason {
    /// The reason in the app's words.
    public var shownText: String {
        switch self {
        case .sameSong: "The same song"
        case .sameAlbum: "The same album"
        case .sameName: "The same artist"
        case .otherVersion(let mark): "Another version (\(mark.shownName))"
        case .otherAlbum(let album): album.isEmpty ? "On another album" : "On another album: \(album)"
        case .otherLength(let seconds): "A different length (\(seconds) seconds apart)"
        case .noArtistGiven: "No artist was given; only the title matches"
        case .partOfName: "Only part of the name matches"
        case .similarTitle: "A similar title"
        case .artistNotOnServer: "The artist isn't on your server"
        case .notOnServer: "Not on your server"
        case .notChecked: "Couldn't be checked with your server"
        case .refused: "You refused the close match"
        }
    }
}

extension VersionMark {
    public var shownName: String {
        switch self {
        case .live: "live"
        case .acoustic: "acoustic"
        case .demo: "demo"
        case .remix: "remix"
        case .instrumental: "instrumental"
        case .edit: "edit"
        case .mono: "mono"
        case .remaster: "remaster"
        case .edition: "another edition"
        }
    }
}
