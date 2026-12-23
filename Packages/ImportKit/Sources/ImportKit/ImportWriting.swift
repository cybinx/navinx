import Foundation

/// The server's writes the import makes (the app gives them, over its Subsonic client).
public protocol ImportWriter: Sendable {
    /// The names of the user's own playlists, for the same-name rule.
    func ownedPlaylistNames() async throws -> [String]
    /// Makes a playlist with these songs in this order, and gives its ID.
    func createPlaylist(name: String, songIDs: [String]) async throws -> String
    func playlistSongIDs(_ playlistID: String) async throws -> [String]
    /// Replaces a playlist's songs with these, in this order.
    func setPlaylistSongs(_ playlistID: String, songIDs: [String]) async throws
    func favourite(songIDs: [String], albumIDs: [String], artistIDs: [String]) async throws
    /// A failure in the app's words.
    func describe(_ error: any Error) -> String
}

/// What the writes did: what was made, what failed and why, and what the list now remembers.
public struct ImportOutcome: Sendable, Hashable {
    public struct Made: Sendable, Hashable {
        public var name: String
        public var songCount: Int
    }

    public struct Failure: Sendable, Hashable {
        /// The playlist's name, or "Liked Songs", "Albums", "Artists".
        public var part: String
        public var message: String
    }

    public var madePlaylists: [Made] = []
    /// Songs added to playlists made before (Check Again).
    public var addedSongs = 0
    /// Songs that already stood at their place in their playlist, so they only left the list (N109).
    public var alreadyThereSongs = 0
    public var favouritedSongs = 0
    public var favouritedAlbums = 0
    public var favouritedArtists = 0
    public var failures: [Failure] = []

    public init() {}

    /// Nothing went to the server: no playlist made, no song added, nothing favourited.
    public var wroteNothing: Bool {
        madePlaylists.isEmpty && addedSongs == 0 && favouritedSongs == 0 && favouritedAlbums == 0 && favouritedArtists == 0
    }
}

/// The Done page's heading: all of it in, most of it in (something failed), nothing in (every write
/// failed, N109), or nothing made yet (all of it was only remembered, as when every part waits).
public struct ImportDoneHeading: Sendable, Hashable {
    public enum Mark: Sendable, Hashable { case allIn, mostIn, nothingIn, nothingMade }

    public var mark: Mark
    public var title: String
    /// The line under the title (only when nothing was made or nothing got in).
    public var line: String?

    /// `remembered`: the groups the import put on the Missing Music list.
    public init(outcome: ImportOutcome, remembered: [MissingGroup]) {
        if !outcome.failures.isEmpty, outcome.wroteNothing {
            mark = .nothingIn
            title = "Nothing was imported."
            line = "Your server didn't take any of it. It's kept on your Missing Music list, so nothing is lost."
        } else if !outcome.failures.isEmpty {
            mark = .mostIn
            title = "Most of it is in."
        } else if !outcome.wroteNothing {
            mark = .allIn
            title = "Your music is in."
        } else {
            mark = .nothingMade
            title = "Nothing made yet."
            switch remembered.filter({ $0.kind == .playlist }).count {
            case 0:
                line = "Everything is kept on your Missing Music list. Check Again there when your server has more music."
            case 1:
                line = "1 playlist waits for its missing songs. Check Again on your Missing Music list makes it when they arrive."
            case let count:
                line = "\(count) playlists wait for their missing songs. Check Again on your Missing Music list makes them when they arrive."
            }
        }
    }
}

/// The writes, after the one confirm. A failure never loses the rest: each playlist and each batch of
/// favourites goes on its own, and what couldn't be written is remembered on the Missing Music list as
/// found, so Check Again writes it.
public enum ImportWriting {
    /// Favourites per request.
    public static let favouriteBatch = 100

    /// The import's writes. Gives the outcome and the groups to add to the Missing Music list.
    public static func run(
        _ plan: ImportPlan,
        writer: some ImportWriter,
        progress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async -> (outcome: ImportOutcome, remember: [MissingGroup]) {
        var outcome = ImportOutcome()
        var remember = plan.remember
        var taken = Set(((try? await writer.ownedPlaylistNames()) ?? []).map(ImportNaming.key))
        let batches = [plan.favouriteSongs, plan.favouriteAlbums, plan.favouriteArtists]
            .reduce(0) { $0 + ($1.count + favouriteBatch - 1) / favouriteBatch }
        let total = plan.playlists.count + batches
        var done = 0
        await progress(0, total)

        for playlist in plan.playlists {
            let name = ImportNaming.name(for: playlist.sourceName, source: plan.source, taken: taken)
            do {
                let id = try await writer.createPlaylist(name: name, songIDs: playlist.songIDs)
                taken.insert(ImportNaming.key(name))
                outcome.madePlaylists.append(.init(name: name, songCount: playlist.songIDs.count))
                if !playlist.missing.isEmpty {
                    remember.append(MissingGroup(kind: .playlist, name: name, source: plan.source, waits: false, playlistID: id, entries: playlist.missing))
                }
            } catch {
                // Kept whole (found songs with their IDs): Check Again makes it.
                outcome.failures.append(.init(part: playlist.sourceName, message: writer.describe(error)))
                remember.append(MissingGroup(kind: .playlist, name: playlist.sourceName, source: plan.source, waits: false, entries: playlist.entries))
            }
            done += 1
            await progress(done, total)
        }

        for (kind, entries) in [(MissingGroup.Kind.savedSongs, plan.favouriteSongs), (.albums, plan.favouriteAlbums), (.artists, plan.favouriteArtists)] {
            var unwritten: [MissingEntry] = []
            var start = 0
            while start < entries.count {
                let batch = Array(entries[start..<min(start + favouriteBatch, entries.count)])
                start += favouriteBatch
                let ids = batch.compactMap(\.foundID)
                do {
                    switch kind {
                    case .savedSongs: try await writer.favourite(songIDs: ids, albumIDs: [], artistIDs: [])
                    case .albums: try await writer.favourite(songIDs: [], albumIDs: ids, artistIDs: [])
                    case .artists: try await writer.favourite(songIDs: [], albumIDs: [], artistIDs: ids)
                    case .playlist: break
                    }
                    switch kind {
                    case .savedSongs: outcome.favouritedSongs += ids.count
                    case .albums: outcome.favouritedAlbums += ids.count
                    case .artists: outcome.favouritedArtists += ids.count
                    case .playlist: break
                    }
                } catch {
                    if unwritten.isEmpty {
                        outcome.failures.append(.init(part: Self.title(of: kind, source: plan.source), message: writer.describe(error)))
                    }
                    unwritten += batch
                }
                done += 1
                await progress(done, total)
            }
            guard !unwritten.isEmpty else { continue }
            if let index = remember.firstIndex(where: { $0.kind == kind && !$0.waits }) {
                remember[index].entries += unwritten
            } else {
                remember.append(MissingGroup(kind: kind, source: plan.source, waits: false, entries: unwritten))
            }
        }
        return (outcome, remember.filter { !$0.entries.isEmpty })
    }

    /// The writes the list can make now (`MissingList.writes()`), each applied to the list once it went
    /// through. One that fails stays on the list as it was, found, for the next Check Again.
    public static func run(
        _ list: inout MissingList,
        writer: some ImportWriter,
        progress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async -> ImportOutcome {
        var outcome = ImportOutcome()
        let writes = list.writes()
        var taken: Set<String>?
        await progress(0, writes.count)
        for (number, write) in writes.enumerated() {
            let group = list.groups.first { $0.id == write.group }
            let part = group.map { title(of: $0) } ?? ""
            do {
                switch write {
                case .insert(let groupID, let playlistID, let songs):
                    let current = try await writer.playlistSongIDs(playlistID)
                    // As the playlist's page shows them: after their neighbours (C79), else by place.
                    let settled = group.map { MissingPlacement.settling(songs, group: $0, into: current) }
                        ?? .init(songIDs: MissingList.placing(songs, into: current, missingPositions: list.missingPositions(of: groupID)), added: songs)
                    // Another device with the same list, or a write whose answer never came, may have put
                    // them there already (N109): nothing to write then.
                    if !settled.added.isEmpty { try await writer.setPlaylistSongs(playlistID, songIDs: settled.songIDs) }
                    list.written(write)
                    outcome.addedSongs += settled.added.count
                    outcome.alreadyThereSongs += settled.alreadyThere.count
                case .create(_, let name, let songIDs, _):
                    if taken == nil { taken = Set(((try? await writer.ownedPlaylistNames()) ?? []).map(ImportNaming.key)) }
                    let made = ImportNaming.name(for: name, source: group?.source ?? .spotifyDataDownload, taken: taken ?? [])
                    let id = try await writer.createPlaylist(name: made, songIDs: songIDs)
                    taken?.insert(ImportNaming.key(made))
                    list.written(write, playlistID: id, name: made)
                    outcome.madePlaylists.append(.init(name: made, songCount: songIDs.count))
                case .favouriteSongs(_, let ids, _):
                    try await favourite(ids) { try await writer.favourite(songIDs: $0, albumIDs: [], artistIDs: []) }
                    list.written(write)
                    outcome.favouritedSongs += ids.count
                case .favouriteAlbums(_, let ids, _):
                    try await favourite(ids) { try await writer.favourite(songIDs: [], albumIDs: $0, artistIDs: []) }
                    list.written(write)
                    outcome.favouritedAlbums += ids.count
                case .favouriteArtists(_, let ids, _):
                    try await favourite(ids) { try await writer.favourite(songIDs: [], albumIDs: [], artistIDs: $0) }
                    list.written(write)
                    outcome.favouritedArtists += ids.count
                }
            } catch {
                outcome.failures.append(.init(part: part, message: writer.describe(error)))
            }
            await progress(number + 1, writes.count)
        }
        return outcome
    }

    private static func favourite(_ ids: [String], _ call: ([String]) async throws -> Void) async throws {
        var start = 0
        while start < ids.count {
            try await call(Array(ids[start..<min(start + favouriteBatch, ids.count)]))
            start += favouriteBatch
        }
    }

    static func title(of group: MissingGroup) -> String {
        group.kind == .playlist ? group.name : title(of: group.kind, source: group.source)
    }

    static func title(of kind: MissingGroup.Kind, source: ImportSource) -> String {
        switch kind {
        case .playlist: "Playlist"
        case .savedSongs: ImportReview.likedTitle(source)
        case .albums: "Albums"
        case .artists: "Artists"
        }
    }
}
