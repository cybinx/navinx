import Foundation
import Observation
import PlaybackKit
import SubsonicKit

/// Smart Downloads (C37, D144): one switch, off until the user turns it on, **answered once for each
/// server** (C47, D164). Favourite songs, the songs of favourite albums and the songs added to
/// downloaded playlists download by themselves, on Wi-Fi only and silently, through their own batch
/// after the user's own downloads. What they fetched goes again once nothing wants it (un-favourited
/// anywhere, taken out of the playlist); a song the user downloaded, or that a downloaded album or
/// playlist has, always stays (`SmartDownloadLogic`). A star taken off in the app counts at once; what only
/// the server's answers say goes after a day of them, on Wi-Fi (N126: `removeLetGo`).
///
/// The catch-up asks the server what's wanted: when the switch goes on, at every connection (at most
/// once a minute), on a return to the foreground and when Wi-Fi comes back (at most every 15 minutes).
/// Nothing runs offline, with the switch off, or while the app is closed. Flutter's seed was "Auto
/// Download Favorites" (hidden by D65): one song at its star, on any network, kept when un-starred.
@Observable
public final class SmartDownloads {
    /// A new key: Flutter's `offline_auto_download_favorites` meant favourite songs alone. Since C47:
    /// on for at least one server (before it, the one switch for the whole app).
    public static let enabledKey = "smart_downloads_enabled"
    /// Each server's answer, by profile ID (C47).
    public static let answersKey = "smart_downloads_servers"

    /// On for the server in use.
    public private(set) var isEnabled = false
    /// Counting the songs for the switch-on question.
    public private(set) var isPreparing = false
    /// The question for a server the user hasn't answered for, once its songs are counted (C47). The
    /// app shows it over whatever is on screen; until it's answered nothing downloads for that server.
    public private(set) var question: Plan?

    /// What the switch-on question shows. Saying yes reads the favourites again: this count may be
    /// minutes old by then.
    public struct Plan: Identifiable {
        public let id = UUID()
        public let songCount: Int
        public let bytes: Int64
        fileprivate let profileID: String?
    }

    private typealias Found = SmartDownloadLogic.Found

    /// Wi-Fi (set by the app).
    @ObservationIgnored public var allowsNetwork: () -> Bool = { false }
    /// The song playing, whose file waits until it stops before going.
    @ObservationIgnored public var currentSongID: () -> String? = { nil }

    /// The time (tests set their own).
    @ObservationIgnored var now: () -> Date = { .now }

    @ObservationIgnored private let downloads: DownloadModel
    @ObservationIgnored private let defaults: UserDefaults
    /// Each server's answer; nil until a server is in use (a build before C47 saved none).
    @ObservationIgnored private var answers: [String: Bool]?
    /// The favourite songs as last read from the server and changed here since; nil until a catch-up
    /// has read them.
    @ObservationIgnored private var starredSongIDs: Set<String>?
    /// A star taken off in the app removes nothing until a catch-up has read this server's favourites, and
    /// its answer is one to act on (`SmartDownloadLogic.confirmsRemoval`).
    @ObservationIgnored private var mayRemove = false
    @ObservationIgnored private var catchUpTask: Task<Void, Never>?
    @ObservationIgnored private var catchUpGeneration = 0
    /// Asking the server about songs whose day is up (N126).
    @ObservationIgnored private var removalTask: Task<Void, Never>?
    @ObservationIgnored private var lastCatchUp: (profileID: String?, at: Date)?
    /// The stars changed in the app while the running catch-up reads the server: its answer is older
    /// than they are, so they go on top of it (C47).
    @ObservationIgnored private var changesDuringRead: [SmartDownloadLogic.StarChange] = []
    /// Songs to remove once they stop playing.
    @ObservationIgnored private var pendingRemovals: Set<String> = []
    /// While a catch-up refreshes the downloaded playlists, their changes are its own to apply.
    @ObservationIgnored private var playlistReads = 0

    public init(downloads: DownloadModel, defaults: UserDefaults = .standard) {
        self.downloads = downloads
        self.defaults = defaults
        answers = defaults.dictionary(forKey: Self.answersKey) as? [String: Bool]
        serverChanged()
    }

    /// Whether their batch may run now.
    public var mayDownload: Bool { isEnabled && allowsNetwork() }

    // MARK: The server in use

    /// Another server or account, or none (`DownloadModel` says so before anything of the new one
    /// runs): everything known about the old one is dropped, so its favourites never decide what the
    /// new one keeps, and the new one gets its own catch-up (C47, the check's C3).
    public func serverChanged() {
        catchUpGeneration += 1
        catchUpTask?.cancel()
        catchUpTask = nil
        removalTask?.cancel()
        removalTask = nil
        starredSongIDs = nil
        mayRemove = false
        pendingRemovals = []
        changesDuringRead = []
        lastCatchUp = nil
        question = nil
        let profileID = downloads.profileID
        if answers == nil {
            answers = SmartDownloadLogic.answers(
                saved: nil, wasOn: defaults.bool(forKey: Self.enabledKey), profileID: profileID
            )
            if let answers { defaults.set(answers, forKey: Self.answersKey) }
        }
        isEnabled = profileID.flatMap { answers?[$0] } ?? false
    }

    private func setAnswer(_ value: Bool) {
        guard let profileID = downloads.profileID else { return }
        var all = answers ?? [:]
        all[profileID] = value
        answers = all
        defaults.set(all, forKey: Self.answersKey)
        defaults.set(all.values.contains(true), forKey: Self.enabledKey)
        isEnabled = value
    }

    // MARK: The switch

    /// Reads what the switch would download, for the question. Nil when the server can't be asked.
    public func prepare() async -> Plan? {
        guard let client = downloads.activeClient, !isPreparing else { return nil }
        isPreparing = true
        defer { isPreparing = false }
        let profileID = downloads.profileID
        guard let found = try? await find(client: client, profileID: profileID),
              downloads.profileID == profileID else { return nil }
        let songs = SmartDownloadLogic.songsToFetch(
            found.songs, downloaded: downloads.downloadedIDs, isEnabled: true, skipping: downloads.records.removedByHand
        )
        return Plan(songCount: songs.count, bytes: SmartDownloadLogic.totalSize(songs), profileID: profileID)
    }

    /// The user said yes, for this server. The favourites are read again: the question may have
    /// stood open for a while, and stars changed meanwhile (the check's C4).
    public func turnOn(with plan: Plan) {
        guard downloads.profileID == plan.profileID else { return }
        question = nil
        setAnswer(true)
        lastCatchUp = nil
        catchUp(minimumGap: 0)
    }

    /// "Not Now" on a server's question: off for that server, until switched on in Settings.
    public func decline(_ plan: Plan) {
        question = nil
        guard downloads.profileID == plan.profileID else { return }
        setAnswer(false)
    }

    /// Stops what's queued and keeps what's here (D144). For the server in use.
    public func turnOff() {
        setAnswer(false)
        catchUpGeneration += 1
        catchUpTask?.cancel()
        catchUpTask = nil
        removalTask?.cancel()
        removalTask = nil
        starredSongIDs = nil
        mayRemove = false
        pendingRemovals = []
        changesDuringRead = []
        downloads.cancelAutomatic()
    }

    // MARK: When it runs

    /// Signed in online (every connection change). A server not answered for yet is asked first.
    public func connected() {
        if let profileID = downloads.profileID, let answers, SmartDownloadLogic.needsAsking(answers, profileID: profileID) {
            ask()
        } else {
            catchUp(minimumGap: 60)
        }
    }

    /// Counts the new server's songs, then puts the question; with nothing to download there is
    /// nothing to ask, as in Settings.
    private func ask() {
        guard question == nil, !isPreparing else { return }
        Task {
            guard let plan = await prepare(), let profileID = downloads.profileID, plan.profileID == profileID,
                  let answers, SmartDownloadLogic.needsAsking(answers, profileID: profileID) else { return }
            if plan.songCount == 0 {
                turnOn(with: plan)
            } else {
                question = plan
            }
        }
    }

    /// Back from the background.
    public func returnedToForeground() { catchUp(minimumGap: 15 * 60) }

    /// Wi-Fi came or went: the batch stops or carries on, and a catch-up is due on Wi-Fi.
    public func networkChanged() {
        downloads.automaticConditionsChanged()
        if allowsNetwork() { catchUp(minimumGap: 15 * 60) }
    }

    /// The player's events: a song's star (every way the app stars one goes through the player), and a
    /// song that stopped playing, whose file may now go.
    public func handle(_ event: ListenEvent) {
        switch event {
        case .starred(let song, let isStarred):
            songStarChanged(song, isStarred: isStarred)
        case .finished(let song, _, _, _):
            if pendingRemovals.contains(song.id) { removeUnwanted(among: [song.id]) }
        default:
            break
        }
    }

    /// The album page's heart, which the server has taken.
    public func albumStarChanged(_ album: Album, isStarred: Bool) {
        guard isEnabled else { return }
        if isStarred {
            let profileID = downloads.profileID
            Task {
                var songs = album.songs
                if songs.isEmpty, let client = downloads.activeClient {
                    songs = (try? await client.album(id: album.id))?.songs ?? []
                }
                guard isEnabled, !songs.isEmpty, downloads.profileID == profileID else { return }
                note(.album(id: album.id, songs: songs, isStarred: true))
                var albums = downloads.smartAlbums
                albums[album.id] = songs.map(\.id)
                downloads.setSmartAlbums(albums)
                // Favourited again: a download removed by hand before comes back.
                downloads.forgetRemovals(Set(songs.map(\.id)))
                downloads.queueAutomatic(songs)
            }
        } else {
            note(.album(id: album.id, songs: [], isStarred: false))
            var albums = downloads.smartAlbums
            let ids = albums.removeValue(forKey: album.id) ?? album.songs.map(\.id)
            downloads.setSmartAlbums(albums)
            dropFromBatch(Set(ids))
            removeUnwanted(among: Set(ids))
        }
    }

    /// A downloaded playlist's page brought a changed list. What's gone from it isn't fetched; files already here
    /// wait for the catch-ups (N126): a server missing some music sends a shorter list too.
    public func playlistChanged(songs: [Song], old: [Song]) {
        guard isEnabled, playlistReads == 0 else { return }
        downloads.queueAutomatic(songs)
        let gone = Set(old.map(\.id)).subtracting(songs.map(\.id))
        dropFromBatch(gone)
    }

    private func songStarChanged(_ song: Song, isStarred: Bool) {
        guard isEnabled else { return }
        note(.song(song, isStarred: isStarred))
        if isStarred {
            starredSongIDs?.insert(song.id)
            downloads.forgetRemovals([song.id])
            downloads.queueAutomatic([song])
        } else {
            starredSongIDs?.remove(song.id)
            guard !albumSongIDs.contains(song.id) else { return }
            dropFromBatch([song.id])
            removeUnwanted(among: [song.id])
        }
    }

    private func note(_ change: SmartDownloadLogic.StarChange) {
        if catchUpTask != nil { changesDuringRead.append(change) }
    }

    // MARK: The catch-up

    private func catchUp(minimumGap: TimeInterval) {
        guard isEnabled, catchUpTask == nil, let client = downloads.activeClient else { return }
        let profileID = downloads.profileID
        if let last = lastCatchUp, last.profileID == profileID, now().timeIntervalSince(last.at) < minimumGap { return }
        lastCatchUp = (profileID, now())
        catchUpGeneration += 1
        let generation = catchUpGeneration
        changesDuringRead = []
        catchUpTask = Task {
            let found = try? await find(client: client, profileID: profileID)
            guard generation == catchUpGeneration else { return }
            catchUpTask = nil
            let changes = changesDuringRead
            changesDuringRead = []
            // Switched off or to another server meanwhile: what it found isn't for these records.
            guard isEnabled, !Task.isCancelled, downloads.profileID == profileID else { return }
            guard let found else {
                // The server didn't answer: the next connection or return tries again, not in 15 minutes.
                lastCatchUp = nil
                return
            }
            apply(SmartDownloadLogic.applying(changes, to: found))
        }
    }

    /// Everything the switch wants, from the server: favourite songs and albums (each album asked for
    /// only if its songs aren't all here, one after another), and the downloaded playlists as they are
    /// now (their saved lists brought up to date). Throws if the favourites can't be read, or if the
    /// server in use changed meanwhile (`profileID` is the one it reads for).
    private func find(client: SubsonicClient, profileID: String?) async throws -> Found {
        let starred = try await client.starred()
        var found = Found(songs: starred.songs, starredSongIDs: Set(starred.songs.map(\.id)))
        let known = downloads.smartAlbums
        let toFetch = Set(SmartDownloadLogic.albumsToFetch(
            starred: starred.albums, known: known, downloaded: downloads.downloadedIDs
        ).map(\.id))
        for album in starred.albums {
            try Task.checkCancellation()
            var full: Album?
            if toFetch.contains(album.id) {
                do {
                    full = try await client.album(id: album.id)
                } catch {
                    if !SmartDownloadLogic.saysNotFound(error) { found.isComplete = false }
                }
            }
            if let full, !full.songs.isEmpty {
                found.albums[album.id] = full.songs.map(\.id)
                found.songs += full.songs
            } else if let ids = known[album.id] {
                // All here, or the server didn't answer, or it has none of its songs just now: as last known.
                found.albums[album.id] = ids
            }
        }
        playlistReads += 1
        defer { playlistReads -= 1 }
        for playlist in downloads.downloadedPlaylists {
            try Task.checkCancellation()
            var fresh: Playlist?
            do {
                fresh = try await client.playlist(id: playlist.id)
            } catch {
                if !SmartDownloadLogic.saysNotFound(error) { found.isComplete = false }
            }
            // Another server's records are loaded by now: its playlists aren't this read's to touch.
            guard downloads.profileID == profileID else { throw CancellationError() }
            // A list come back empty is as last known (N126): so it looks while the server has no music.
            if fresh?.songs?.isEmpty != false { fresh = nil }
            let songs = fresh?.songs ?? playlist.songs ?? []
            if fresh != nil { downloads.refresh(collectionID: playlist.id, songs: songs) }
            found.songs += songs
            found.playlistSongIDs.formUnion(songs.map(\.id))
        }
        return found
    }

    private func apply(_ found: Found) {
        mayRemove = SmartDownloadLogic.confirmsRemoval(starredSongIDs: found.starredSongIDs, previous: starredSongIDs)
        starredSongIDs = found.starredSongIDs
        downloads.setSmartAlbums(found.albums)
        // A download removed by hand stays away only while it's still wanted here.
        downloads.keepRemovals(among: found.wantedIDs)
        downloads.queueAutomatic(found.songs, replacing: true)
        // What the answer doesn't ask for only starts, or ends, its wait (N126).
        let unwanted = SmartDownloadLogic.removable(records: downloads.records, wanted: found.wantedIDs, isEnabled: isEnabled)
        let counts = SmartDownloadLogic.countsTowardsRemoval(found)
        let since = SmartDownloadLogic.unwantedSince(downloads.unwantedSince, unwanted: unwanted, counts: counts, now: now())
        downloads.setUnwantedSince(since)
        if counts { removeLetGo(SmartDownloadLogic.dueForRemoval(since, now: now())) }
    }

    // MARK: Removing

    private var albumSongIDs: Set<String> { Set(downloads.smartAlbums.values.flatMap { $0 }) }

    /// Songs no longer wanted leave the batch before they download.
    private func dropFromBatch(_ ids: Set<String>) {
        guard !ids.isEmpty, let queued = downloads.records.collections[SmartDownloadLogic.batchID]?.songs else { return }
        let kept = queued.filter { !ids.contains($0.id) || wanted.contains($0.id) }
        if kept.count != queued.count { downloads.queueAutomatic(kept, replacing: true) }
    }

    private var wanted: Set<String> { (starredSongIDs ?? []).union(albumSongIDs) }

    /// The songs two answers a day apart no longer asked for (N126): on Wi-Fi, each is asked about by itself first, and
    /// its file goes only if the server still has the song and neither it nor its album is a favourite. One the server
    /// can't find stays, as its file may be the last copy; it's asked about again after another day.
    private func removeLetGo(_ due: Set<String>) {
        guard !due.isEmpty, removalTask == nil, allowsNetwork(), let client = downloads.activeClient else { return }
        removalTask = Task {
            var albums: [String: Bool] = [:]
            var letGo = Set<String>()
            // The song playing is left for the next catch-up.
            for id in due.sorted() where id != currentSongID() {
                let answer = await isLetGo(id, client: client, starredAlbums: &albums)
                guard !Task.isCancelled else { return }
                // No answer, or off Wi-Fi: the rest waits.
                guard let answer, allowsNetwork() else { break }
                if answer {
                    letGo.insert(id)
                    // A few at a time, as each removal works the lists out again.
                    if letGo.count == 50 {
                        removeNow(letGo)
                        letGo = []
                    }
                } else {
                    var since = downloads.unwantedSince
                    since[id] = now()
                    downloads.setUnwantedSince(since)
                }
            }
            removeNow(letGo)
            removalTask = nil
        }
    }

    /// One favourited, downloaded by hand or started while the server was asked stays.
    private func removeNow(_ songIDs: Set<String>) {
        guard !songIDs.isEmpty, allowsNetwork() else { return }
        var ids = SmartDownloadLogic.removable(
            records: downloads.records, wanted: wanted, isEnabled: isEnabled, candidates: songIDs
        )
        if let current = currentSongID() { ids.remove(current) }
        downloads.removeAutomatic(ids)
    }

    /// Whether the server has the song and it's no favourite, nor is its album. Nil without an answer.
    private func isLetGo(_ songID: String, client: SubsonicClient, starredAlbums: inout [String: Bool]) async -> Bool? {
        do {
            let song = try await client.song(id: songID)
            guard song.id == songID, !song.starred else { return false }
            guard let albumID = song.albumID else { return true }
            if let isStarred = starredAlbums[albumID] { return !isStarred }
            let isStarred = try await client.album(id: albumID).starred
            starredAlbums[albumID] = isStarred
            return !isStarred
        } catch SubsonicError.api {
            return false
        } catch {
            return nil
        }
    }

    /// Removes what Smart Downloads fetched and nothing wants, of the songs un-favourited here (only once this
    /// server's favourites are known); the song playing waits until it stops.
    private func removeUnwanted(among candidates: Set<String>) {
        guard mayRemove, starredSongIDs != nil else { return }
        var ids = SmartDownloadLogic.removable(
            records: downloads.records, wanted: wanted, isEnabled: isEnabled, candidates: candidates
        )
        pendingRemovals.subtract(candidates)
        if let current = currentSongID(), ids.remove(current) != nil { pendingRemovals.insert(current) }
        downloads.removeAutomatic(ids)
    }
}
