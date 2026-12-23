import Foundation
import SubsonicKit

/// Smart Downloads' choices (C37, D144), with nothing of the app's state: what to fetch, which albums
/// to ask the server for, and which files may go. **Only a song Smart Downloads fetched itself (its
/// record's `automatic` mark) is ever removed**, and never while a downloaded album or playlist has
/// it; with the switch off nothing is fetched or removed.
public nonisolated enum SmartDownloadLogic: Sendable {
    /// The batch the smart downloads go through: never Favorites' own "favorites" (Download All),
    /// whose songs are the user's.
    public static let batchID = "smart-downloads"

    /// The wanted songs not on the phone, each once, in order. `skipping`: the songs whose download
    /// the user removed by hand, which stay away until they download or favourite them again (C47).
    public static func songsToFetch(
        _ wanted: [Song], downloaded: Set<String>, isEnabled: Bool, skipping: Set<String> = []
    ) -> [Song] {
        guard isEnabled else { return [] }
        var seen = Set<String>()
        return wanted.filter { !downloaded.contains($0.id) && !skipping.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// What a catch-up found on the server.
    public struct Found: Equatable, Sendable {
        /// Favourite songs, then favourite albums' songs, then downloaded playlists' songs.
        public var songs: [Song] = []
        public var starredSongIDs: Set<String> = []
        /// Each favourite album's song IDs.
        public var albums: [String: [String]] = [:]
        /// The downloaded playlists' songs, as the server has them now.
        public var playlistSongIDs: Set<String> = []
        /// False when the server left part of it unanswered (N126): what's missing from it means nothing.
        var isComplete = true

        /// Everything the switch wants on the phone.
        public var wantedIDs: Set<String> {
            starredSongIDs.union(albums.values.flatMap { $0 }).union(playlistSongIDs)
        }
    }

    /// A star the user changed in the app while a catch-up was reading the server (C47).
    public enum StarChange: Equatable, Sendable {
        case song(Song, isStarred: Bool)
        case album(id: String, songs: [Song], isStarred: Bool)
    }

    /// `found` with the stars changed in the app since its read began put on top, in the order they
    /// were made: the server was asked before them, so its answer is the older one. A song no longer
    /// wanted by anything leaves the list.
    public static func applying(_ changes: [StarChange], to found: Found) -> Found {
        guard !changes.isEmpty else { return found }
        var result = found
        for change in changes {
            switch change {
            case .song(let song, true):
                result.starredSongIDs.insert(song.id)
                result.songs.append(song)
            case .song(let song, false):
                result.starredSongIDs.remove(song.id)
            case .album(let id, let songs, true):
                result.albums[id] = songs.map(\.id)
                result.songs += songs
            case .album(let id, _, false):
                result.albums[id] = nil
            }
        }
        let wanted = result.wantedIDs
        result.songs = result.songs.filter { wanted.contains($0.id) }
        return result
    }

    /// Whether a star taken off in the app may remove files at once, by the last catch-up's answer. One that lists no favourite song at all (a
    /// server or proxy error can read that way) removes nothing, unless the catch-up before it in
    /// this run of the app found none either (`previous`; nil before the first).
    public static func confirmsRemoval(starredSongIDs: Set<String>, previous: Set<String>?) -> Bool {
        !starredSongIDs.isEmpty || previous?.isEmpty == true
    }

    // MARK: What the server's answers may remove (N126)

    /// How long the server's answers must agree that a song is no longer wanted before its file goes. A day: a
    /// night's job replacing files, a restart or a disk that dropped out is over by then, and a server
    /// looked at only at the same hour each day is still looked at twice.
    static let removalWait: TimeInterval = 24 * 60 * 60

    /// Whether an answer counts towards a removal: a whole one that asks for something. One that asks for nothing
    /// at all is what a server without its music gives too.
    static func countsTowardsRemoval(_ found: Found) -> Bool { found.isComplete && !found.wantedIDs.isEmpty }

    /// `known` after another answer: a song it wants again (or that has gone from here) leaves; one not wanted for
    /// the first time joins, if the answer counts.
    static func unwantedSince(
        _ known: [String: Date], unwanted: Set<String>, counts: Bool, now: Date
    ) -> [String: Date] {
        // A time ahead of the clock (set back since) starts again.
        var result = known.filter { unwanted.contains($0.key) }.mapValues { min($0, now) }
        if counts { for id in unwanted where result[id] == nil { result[id] = now } }
        return result
    }

    /// The songs not wanted for long enough.
    static func dueForRemoval(_ since: [String: Date], now: Date) -> Set<String> {
        Set(since.filter { now.timeIntervalSince($0.value) >= removalWait }.keys)
    }

    /// The server's own "not found" (Subsonic's code 70), not a proxy's 404 or any other failure.
    static func saysNotFound(_ error: any Error) -> Bool {
        if case SubsonicError.api(code: 70, _) = error { return true }
        return false
    }

    /// Each server's answer to the switch-on question (C47, D164): asked once per server. A build
    /// before C47 kept one switch for the whole app (`wasOn`): the server in use when this first runs
    /// has been answered.
    public static func answers(saved: [String: Bool]?, wasOn: Bool, profileID: String?) -> [String: Bool]? {
        if let saved { return saved }
        guard let profileID else { return nil }
        return wasOn ? [profileID: true] : [:]
    }

    /// A server with no answer yet is asked only while the feature is in use on another one: it is
    /// off until switched on.
    public static func needsAsking(_ answers: [String: Bool], profileID: String) -> Bool {
        answers[profileID] == nil && answers.values.contains(true)
    }

    /// The favourite albums to ask the server for: those not fetched before, or with a song missing.
    /// An album whose saved songs are all here needs no request.
    public static func albumsToFetch(starred: [Album], known: [String: [String]], downloaded: Set<String>) -> [Album] {
        starred.filter { album in
            guard let ids = known[album.id], !ids.isEmpty else { return true }
            return !ids.allSatisfy(downloaded.contains)
        }
    }

    /// Every song a downloaded album or playlist has: the user's, never removed for the switch.
    public static func neededByCollections(_ records: DownloadRecords) -> Set<String> {
        Set(records.collections.values.filter { $0.kind != .songs }.flatMap { $0.songs.map(\.id) })
    }

    /// The files that may go: fetched by Smart Downloads, no longer wanted (`wanted`: the favourite
    /// songs and the favourite albums' songs), and in no downloaded album or playlist. `candidates`
    /// limits it to some songs (one un-starred here); nil looks at all.
    public static func removable(
        records: DownloadRecords,
        wanted: Set<String>,
        isEnabled: Bool,
        candidates: Set<String>? = nil
    ) -> Set<String> {
        guard isEnabled else { return [] }
        let needed = neededByCollections(records)
        var result = Set<String>()
        for (id, record) in records.songs where record.automatic == true {
            if let candidates, !candidates.contains(id) { continue }
            if wanted.contains(id) || needed.contains(id) { continue }
            result.insert(id)
        }
        return result
    }

    /// Bytes the songs will take, from the sizes the server gave (songs without one count as none).
    public static func totalSize(_ songs: [Song]) -> Int64 {
        songs.reduce(0) { $0 + Int64($1.size ?? 0) }
    }
}
