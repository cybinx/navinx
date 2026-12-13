import Foundation

/// One remembered song, album or artist: what the user had, where it belongs and at which place.
public struct MissingEntry: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID
    /// The song's or album's title, or the artist's name.
    public var title: String
    /// The song's or album's artist (empty for an artist entry).
    public var artist: String
    public var album: String?
    public var duration: TimeInterval?
    /// Its place in the source's order (a playlist's song from 0, a liked song, album or artist in the
    /// source's list).
    public var position: Int
    /// The server's ID once it is found but not yet written (a write that failed, or a waiting part
    /// not complete yet). Nil: still missing.
    public var foundID: String?
    /// A playlist song's neighbour: the nearest earlier song of the source that is on the server, so the
    /// playlist's page can show it in its place however the playlist has changed since (C79). Nil in
    /// lists saved before it was kept, and for liked songs, albums and artists.
    public var anchor: MissingAnchor?

    public init(id: UUID = UUID(), title: String, artist: String, album: String? = nil, duration: TimeInterval? = nil, position: Int, foundID: String? = nil, anchor: MissingAnchor? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.foundID = foundID
        self.anchor = anchor
    }

    public var isMissing: Bool { foundID == nil }

    /// The saved form's keys (D171: a renamed property must not move them).
    private enum CodingKeys: String, CodingKey {
        case id = "id"
        case title = "title"
        case artist = "artist"
        case album = "album"
        case duration = "duration"
        case position = "position"
        case foundID = "foundID"
        case anchor = "anchor"
    }

    /// A playlist's songs (all of them, in the source's order, found ones with their IDs) each with its
    /// anchor: the found song before it, or the start.
    static func anchored(_ entries: [MissingEntry]) -> [MissingEntry] {
        var current = MissingAnchor.start
        return entries.sorted { $0.position < $1.position }.map { entry in
            var entry = entry
            entry.anchor = current
            if let found = entry.foundID { current = .after(found) }
            return entry
        }
    }

    init(song: ImportedSong, position: Int, foundID: String?) {
        self.init(title: song.title, artist: song.artist, album: song.album, duration: song.duration, position: position, foundID: foundID)
    }

    public var asSong: ImportedSong { ImportedSong(title: title, artist: artist, album: album, duration: duration) }
    var asAlbum: ImportedAlbum { ImportedAlbum(title: title, artist: artist) }
    var asArtist: ImportedArtist { ImportedArtist(name: title) }
}

/// Where a remembered playlist song stood (C79): first, or just after a song that is on the server.
/// Saved as one string: empty for the start, else the server song's ID (server IDs are never empty).
public enum MissingAnchor: Sendable, Hashable, Codable {
    /// Nothing before it in the source is on the server.
    case start
    /// Just after this server song.
    case after(String)

    public init(from decoder: any Decoder) throws {
        let id = try decoder.singleValueContainer().decode(String.self)
        self = id.isEmpty ? .start : .after(id)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .start: try container.encode("")
        case .after(let id): try container.encode(id)
        }
    }
}

/// A part of an import with something remembered: a playlist, the liked songs, the albums or the
/// artists.
public struct MissingGroup: Sendable, Hashable, Codable, Identifiable {
    public enum Kind: String, Sendable, Hashable, Codable {
        case playlist, savedSongs, albums, artists
    }

    public var id: UUID
    public var kind: Kind
    /// A playlist's name (as made on the server, or as it will be asked for); empty for the others.
    public var name: String
    public var source: ImportSource
    /// "Wait": nothing of it is written until every entry is found.
    public var waits: Bool
    /// The playlist on the server, once made. Nil for a playlist not made yet: then `entries` hold all
    /// its songs (found ones with their IDs), so it can be made in order later.
    public var playlistID: String?
    public var entries: [MissingEntry]
    /// The source's places that will never be on the server: entries the user removed. Kept so the
    /// songs that do arrive still go to their old places.
    public var gaps: [Int] = []
    public var added: Date

    public init(id: UUID = UUID(), kind: Kind, name: String = "", source: ImportSource, waits: Bool, playlistID: String? = nil, entries: [MissingEntry], added: Date = .now) {
        self.id = id
        self.kind = kind
        self.name = name
        self.source = source
        self.waits = waits
        self.playlistID = playlistID
        self.entries = entries
        self.added = added
    }

    private enum CodingKeys: String, CodingKey {
        case id = "id"
        case kind = "kind"
        case name = "name"
        case source = "source"
        case waits = "waits"
        case playlistID = "playlistID"
        case entries = "entries"
        case gaps = "gaps"
        case added = "added"
    }

    /// The entries still missing.
    public var missing: [MissingEntry] { entries.filter(\.isMissing) }

    /// `entry` is in the playlist now, as `songID`: the later entries that came after the same song
    /// (nothing on the server stood between them) now come after it.
    mutating func moveAnchors(past entry: MissingEntry, to songID: String) {
        guard let anchor = entry.anchor else { return }
        for index in entries.indices where entries[index].position > entry.position && entries[index].anchor == anchor {
            entries[index].anchor = .after(songID)
        }
    }
}

/// A write that the list can make now: from a Check Again, or retrying what an import couldn't write.
public enum MissingWrite: Sendable, Hashable {
    /// Songs into a made playlist, each at its old place (`positions` are the source's).
    case insert(group: UUID, playlistID: String, songs: [PlacedSong])
    /// A playlist made with these songs, in order (a waiting playlist now complete, or one whose making
    /// failed or had nothing found yet).
    case create(group: UUID, name: String, songIDs: [String], entryIDs: [UUID])
    case favouriteSongs(group: UUID, ids: [String], entryIDs: [UUID])
    case favouriteAlbums(group: UUID, ids: [String], entryIDs: [UUID])
    case favouriteArtists(group: UUID, ids: [String], entryIDs: [UUID])

    public var group: UUID {
        switch self {
        case .insert(let group, _, _), .create(let group, _, _, _), .favouriteSongs(let group, _, _),
             .favouriteAlbums(let group, _, _), .favouriteArtists(let group, _, _): group
        }
    }

    /// The songs, albums or artists it writes.
    public var count: Int {
        switch self {
        case .insert(_, _, let songs): songs.count
        case .create(_, _, let ids, _), .favouriteSongs(_, let ids, _), .favouriteAlbums(_, let ids, _), .favouriteArtists(_, let ids, _): ids.count
        }
    }
}

public struct PlacedSong: Sendable, Hashable {
    public var entryID: UUID
    public var songID: String
    public var position: Int
}

/// An entry the server has now (Check Again).
public struct Arrival: Sendable, Hashable, Identifiable {
    public var group: UUID
    public var entry: MissingEntry
    public var foundID: String
    /// What the server holds under that name: its title (and album), for a close match's row.
    public var foundTitle: String
    public var foundAlbum: String?
    public var reason: MatchReason
    public var isClose: Bool

    public var id: UUID { entry.id }
}

/// The Missing Music list (C75, D255): what an import couldn't find, kept on the phone only, per
/// account. No tokens and no address: names, places and the server's IDs of the user's own playlists.
public struct MissingList: Sendable, Hashable, Codable {
    public var groups: [MissingGroup]

    public init(groups: [MissingGroup] = []) {
        self.groups = groups
    }

    private enum CodingKeys: String, CodingKey {
        case groups = "groups"
    }

    public var isEmpty: Bool { groups.allSatisfy { $0.entries.isEmpty } }

    /// Every entry still missing.
    public var missingCount: Int { groups.reduce(0) { $0 + $1.missing.count } }

    /// Adds an import's groups (a playlist's or a kind's).
    public mutating func add(_ new: [MissingGroup]) {
        groups += new.filter { !$0.entries.isEmpty }
    }

    /// The user's "it's OK to miss this": one entry goes. A waiting playlist that then has nothing
    /// missing is made at the next Check Again.
    public mutating func remove(entry: UUID) {
        for index in groups.indices {
            for removed in groups[index].entries where removed.id == entry {
                groups[index].gaps.append(removed.position)
            }
            groups[index].entries.removeAll { $0.id == entry }
        }
        dropEmpty()
    }

    public mutating func removeAll() {
        groups = []
    }

    mutating func dropEmpty() {
        groups.removeAll { $0.entries.isEmpty }
    }

    // MARK: - Check Again

    /// The missing entries as the matching's work (Check Again asks the server for them too).
    public var work: MatchWork {
        var songs: [ImportedSong] = [], albums: [ImportedAlbum] = [], artists: [ImportedArtist] = []
        for group in groups {
            for entry in group.missing {
                switch group.kind {
                case .playlist, .savedSongs: songs.append(entry.asSong)
                case .albums: albums.append(entry.asAlbum)
                case .artists: artists.append(entry.asArtist)
                }
            }
        }
        return MatchWork(songs: songs, albums: albums, artists: artists)
    }

    /// The entries the server holds now, against `index` (the saved library): sure ones, and close ones
    /// the user may take. Reads only; nothing changes until `take(_:)`.
    public func arrivals(in index: CatalogIndex) -> [Arrival] {
        arrivals(from: MatchReport(work: work, index: index))
    }

    /// The same from a matching's report (`ImportMatching.run` over `work`, with the server's search).
    public func arrivals(from report: MatchReport) -> [Arrival] {
        var found: [Arrival] = []
        for group in groups {
            for entry in group.entries where entry.isMissing {
                let verdict: (id: String, title: String, album: String?, reason: MatchReason, close: Bool)?
                switch group.kind {
                case .playlist, .savedSongs:
                    let match = report.songs[entry.asSong]
                    verdict = match?.found.map { ($0.id, $0.title, $0.album, match!.reason, match!.isClose) }
                case .albums:
                    let match = report.albums[entry.asAlbum]
                    verdict = match?.found.map { ($0.id, $0.title, nil, match!.reason, match!.isClose) }
                case .artists:
                    let match = report.artists[entry.asArtist]
                    verdict = match?.found.map { ($0.id, $0.name, nil, match!.reason, match!.isClose) }
                }
                if let verdict {
                    found.append(Arrival(group: group.id, entry: entry, foundID: verdict.id, foundTitle: verdict.title, foundAlbum: verdict.album, reason: verdict.reason, isClose: verdict.close))
                }
            }
        }
        return found
    }

    /// How many remembered entries are surely on the server now: the quiet note after a library sync
    /// ("5 missing songs are on your server now"). Against the saved library alone, no server call.
    public func arrivedCount(in index: CatalogIndex) -> Int {
        arrivals(in: index).filter { !$0.isClose }.count
    }

    /// The arrivals the user said yes to become found entries (their IDs kept); nothing is written yet.
    public mutating func take(_ arrivals: [Arrival]) {
        for arrival in arrivals {
            guard let g = groups.firstIndex(where: { $0.id == arrival.group }),
                  let e = groups[g].entries.firstIndex(where: { $0.id == arrival.entry.id }) else { continue }
            groups[g].entries[e].foundID = arrival.foundID
        }
    }

    /// What can be written now from the found entries:
    /// - a made playlist: its found songs inserted at their places;
    /// - a playlist not made yet that doesn't wait: made with what is found (if anything);
    /// - a waiting part: written only when nothing in it is missing;
    /// - liked songs, albums, artists: favourited.
    public func writes() -> [MissingWrite] {
        var result: [MissingWrite] = []
        for group in groups {
            let found = group.entries.filter { !$0.isMissing }.sorted { $0.position < $1.position }
            guard !found.isEmpty else { continue }
            if group.waits, found.count < group.entries.count { continue }
            let ids = found.compactMap(\.foundID)
            let entryIDs = found.map(\.id)
            switch group.kind {
            case .playlist:
                if let playlistID = group.playlistID {
                    let songs = found.map { PlacedSong(entryID: $0.id, songID: $0.foundID!, position: $0.position) }
                    result.append(.insert(group: group.id, playlistID: playlistID, songs: songs))
                } else {
                    result.append(.create(group: group.id, name: group.name, songIDs: ids, entryIDs: entryIDs))
                }
            case .savedSongs: result.append(.favouriteSongs(group: group.id, ids: ids, entryIDs: entryIDs))
            case .albums: result.append(.favouriteAlbums(group: group.id, ids: ids, entryIDs: entryIDs))
            case .artists: result.append(.favouriteArtists(group: group.id, ids: ids, entryIDs: entryIDs))
            }
        }
        return result
    }

    /// A write went through: its entries leave the list; a made playlist keeps its server ID (and its
    /// missing songs), and a waiting one, once made, no longer waits.
    public mutating func written(_ write: MissingWrite, playlistID: String? = nil, name: String? = nil) {
        guard let g = groups.firstIndex(where: { $0.id == write.group }) else { return }
        let done: Set<UUID>
        switch write {
        case .insert(_, _, let songs): done = Set(songs.map(\.entryID))
        case .create(_, _, _, let entryIDs):
            done = Set(entryIDs)
            groups[g].playlistID = playlistID
            if let name { groups[g].name = name }
            groups[g].waits = false
        case .favouriteSongs(_, _, let entryIDs), .favouriteAlbums(_, _, let entryIDs), .favouriteArtists(_, _, let entryIDs):
            done = Set(entryIDs)
        }
        if groups[g].kind == .playlist {
            for entry in groups[g].entries.filter({ done.contains($0.id) }).sorted(by: { $0.position < $1.position }) {
                let songID: String? = switch write {
                case .insert(_, _, let songs): songs.first { $0.entryID == entry.id }?.songID
                default: entry.foundID
                }
                if let songID { groups[g].moveAnchors(past: entry, to: songID) }
            }
        }
        groups[g].entries.removeAll { done.contains($0.id) }
        dropEmpty()
    }

    /// One arrived song, added to its playlist on the playlist's page (C79): its entry leaves the list,
    /// and the songs after it that shared its neighbour now follow it.
    public mutating func added(_ arrival: Arrival) {
        guard let g = groups.firstIndex(where: { $0.id == arrival.group }),
              let playlistID = groups[g].playlistID else { return }
        written(.insert(group: arrival.group, playlistID: playlistID, songs: [PlacedSong(entryID: arrival.entry.id, songID: arrival.foundID, position: arrival.entry.position)]))
    }

    /// Where the found songs of a made playlist go: the playlist on the server has the source's songs
    /// minus the missing ones, so a song from the source's place `p` goes after every song from a place
    /// before `p` that is on the server. `missingPositions` are the places missing before these
    /// arrivals (they included). Clamped to the playlist's length, if the user changed it meanwhile.
    public static func placing(_ arrivals: [PlacedSong], into current: [String], missingPositions: [Int]) -> [String] {
        var songs = current
        var missing = missingPositions.sorted()
        for arrival in arrivals.sorted(by: { $0.position < $1.position }) {
            let before = missing.filter { $0 < arrival.position }.count
            let index = min(max(arrival.position - before, 0), songs.count)
            songs.insert(arrival.songID, at: index)
            if let taken = missing.firstIndex(of: arrival.position) { missing.remove(at: taken) }
        }
        return songs
    }

    /// The places of a group that aren't on the server (its entries, and what the user removed), for
    /// `placing`.
    public func missingPositions(of group: UUID) -> [Int] {
        guard let group = groups.first(where: { $0.id == group }) else { return [] }
        return group.entries.map(\.position) + group.gaps
    }

    // MARK: - Sharing

    /// The list as text, by artist and album, to send to whoever runs the server.
    public func sharedText(title: String = "Missing music") -> String {
        struct Line { let artist: String; let text: String }
        var lines: [Line] = []
        for group in groups {
            let belongs = ImportWriting.title(of: group)
            for entry in group.missing {
                switch group.kind {
                case .playlist, .savedSongs:
                    let album = entry.album.map { " - \($0)" } ?? ""
                    lines.append(Line(artist: entry.artist, text: "\(entry.title)\(album) (\(belongs))"))
                case .albums:
                    lines.append(Line(artist: entry.artist, text: "\(entry.title) (album)"))
                case .artists:
                    lines.append(Line(artist: entry.title, text: "All music (artist)"))
                }
            }
        }
        let byArtist = Dictionary(grouping: lines) { $0.artist.isEmpty ? "Unknown Artist" : $0.artist }
        var text = title + "\n"
        for artist in byArtist.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            text += "\n\(artist)\n"
            var seen = Set<String>()
            for line in byArtist[artist]!.sorted(by: { $0.text.localizedStandardCompare($1.text) == .orderedAscending })
            where seen.insert(line.text).inserted {
                text += "  \(line.text)\n"
            }
        }
        return text
    }
}

/// The list's file: one per account, in Application Support (never the caches, which iOS may
/// empty). Nothing of it leaves the phone.
public struct MissingListStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `account`: a mark that says whose list it is (the app's `AccountKey.mark`: the profile's ID and
    /// a hash of the login, no address or name).
    public func file(for account: String) -> URL {
        let safe = account.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }
        return directory.appending(path: "Missing-\(String(String.UnicodeScalarView(safe))).json")
    }

    public func load(account: String) -> MissingList {
        guard let data = try? Data(contentsOf: file(for: account)),
              let list = try? JSONDecoder().decode(MissingList.self, from: data) else { return MissingList() }
        return list
    }

    public func save(_ list: MissingList, account: String) throws {
        if list.isEmpty {
            try? FileManager.default.removeItem(at: file(for: account))
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(list).write(to: file(for: account), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func remove(account: String) {
        try? FileManager.default.removeItem(at: file(for: account))
    }

    /// Every list kept for a profile (each account it was pointed at), when the profile is removed. The
    /// marks start with the profile's ID.
    public func remove(profileID: UUID) {
        let prefix = "Missing-\(profileID.uuidString)-"
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
