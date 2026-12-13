import Foundation

/// Why a song, album or artist matched as it did. Every result keeps one, so the screens can say it.
public enum MatchReason: Sendable, Hashable {
    // Sure.
    /// The same title by the same artist, on the same album (or the source named none), the same
    /// version and about the same length.
    case sameSong
    /// The same album title by the same artist.
    case sameAlbum
    /// The same artist's name.
    case sameName

    // Close: never taken without the user's yes.
    /// Another version: the mark one side has ("live", "remaster", "deluxe"…).
    case otherVersion(VersionMark)
    /// The same song on another album (the server's album's name).
    case otherAlbum(String)
    /// The same song, a clearly different length (seconds apart).
    case otherLength(Int)
    /// The source names no artist: the title alone matched.
    case noArtistGiven
    /// Only one of the names in the source's artist credit is on the server.
    case partOfName
    /// The same artist and a title alike but for a copy's extra words ("snippet", "official audio"),
    /// not about the same length (C116).
    case similarTitle

    // Missing.
    /// No artist of that name is on the server.
    case artistNotOnServer
    /// The artist is there, this title isn't.
    case notOnServer
    /// The server couldn't be asked (no answer, or past the search limit): it may still be there.
    case notChecked
    /// A close match the user refused.
    case refused
}

/// One song's, album's or artist's result.
public enum MatchVerdict<Found: Sendable & Hashable>: Sendable, Hashable {
    case sure(Found, MatchReason)
    case close(Found, MatchReason)
    case missing(MatchReason)

    public var found: Found? {
        switch self {
        case .sure(let found, _), .close(let found, _): found
        case .missing: nil
        }
    }

    public var reason: MatchReason {
        switch self {
        case .sure(_, let reason), .close(_, let reason), .missing(let reason): reason
        }
    }

    public var isSure: Bool { if case .sure = self { true } else { false } }
    public var isClose: Bool { if case .close = self { true } else { false } }
    public var isMissing: Bool { if case .missing = self { true } else { false } }

    /// Sure beats close beats missing.
    var rank: Int {
        switch self {
        case .sure: 2
        case .close: 1
        case .missing: 0
        }
    }
}

/// The matching rules (C75, C31's carried over).
public enum ImportMatcher {
    /// How far apart two lengths may be for the same recording.
    public static let lengthTolerance: TimeInterval = 3
    /// How far apart two lengths may be for a match that has nothing else to go by but the length: the
    /// same song on another album, or a title alike but for a copy's extra words (C116).
    public static let sameRecordingGap: TimeInterval = 2

    /// A song against what the server holds. A song with no artist whose title starts with one the server
    /// knows ("Artist - Title", a file added to a playlist by hand) is matched as that artist's (C116).
    public static func match(_ song: ImportedSong, in index: CatalogIndex) -> MatchVerdict<CatalogSong> {
        guard ImportNames.artistKey(song.artist).isEmpty else { return matchNamed(song, in: index) }
        if let split = ImportNames.splitArtist(fromTitle: song.title, isArtist: index.knowsArtist) {
            var named = song
            named.artist = split.artist
            named.title = split.title
            let verdict = matchNamed(named, in: index)
            if !verdict.isMissing { return verdict }
        }
        // No artist given: the title alone is never sure.
        let sourceAlbum = song.album.map(ImportNames.albumKey).flatMap { $0.isEmpty ? nil : $0 }
        let candidates = index.songs(titleKey: ImportNames.titleKey(song.title))
        guard let best = candidates.min(by: { order($0, $1, sourceAlbum: sourceAlbum, duration: song.duration) }) else {
            return .missing(.notOnServer)
        }
        return .close(best, .noArtistGiven)
    }

    static func matchNamed(_ song: ImportedSong, in index: CatalogIndex) -> MatchVerdict<CatalogSong> {
        let candidates = index.songs(titleKey: ImportNames.titleKey(song.title))
        let marks = ImportNames.titleMarks(song.title).subtracting([.edition])
        let sourceAlbum = song.album.map(ImportNames.albumKey).flatMap { $0.isEmpty ? nil : $0 }
        func credited(_ songs: [CatalogSong]) -> [CatalogSong] {
            songs.filter { candidate in
                ImportNames.artistsMatch(song.artist, candidate.artistNames)
                    || song.albumArtist.map { ImportNames.artistsMatch($0, candidate.artistNames) } == true
            }
        }
        let byArtist = credited(candidates)
        guard !byArtist.isEmpty else {
            // Nothing under the plain title: a title alike but for a copy's extra words, by the same artist.
            // Sure only at about the same length; else asked.
            let alike = credited(index.songs(looseKey: ImportNames.looseTitleKey(song.title)))
            if let best = alike.min(by: { order($0, $1, sourceAlbum: sourceAlbum, duration: song.duration) }) {
                if let gap = gapBetween(song.duration, best.duration), gap <= sameRecordingGap {
                    return .sure(best, .sameSong)
                }
                return .close(best, .similarTitle)
            }
            return .missing(index.knowsArtist(song.artist) ? .notOnServer : .artistNotOnServer)
        }

        struct Weighed {
            let song: CatalogSong
            let reason: MatchReason?
        }
        let weighed = byArtist.map { candidate -> Weighed in
            let theirs = ImportNames.titleMarks(candidate.title).subtracting([.edition])
            let sameAlbum = sourceAlbum == nil || candidate.album.map(ImportNames.albumKey) == sourceAlbum
            let gap = gapBetween(song.duration, candidate.duration)
            // A remaster mark alone doesn't make another version on the same album: the tags differ,
            // the recording is the album's.
            // An edit, remaster or mono mark with the lengths agreeing is the same recording named another
            // way ("(Extended Edit)" on a copy of the album's cut, C116); live, acoustic, demo, remix and
            // instrumental never are.
            let sameLength = gap.map { $0 <= sameRecordingGap } ?? false
            let loose: Set<VersionMark> = sameLength ? [.remaster, .edit, .mono] : (sourceAlbum != nil && sameAlbum ? [.remaster] : [])
            let versionsDiffer = marks.subtracting(loose) != theirs.subtracting(loose)
            let reason: MatchReason?
            if versionsDiffer {
                let mark = marks.symmetricDifference(theirs).sorted { $0.rawValue < $1.rawValue }.first ?? .remaster
                reason = .otherVersion(mark)
            } else if !sameAlbum, gap.map({ $0 > sameRecordingGap }) ?? true {
                // On another album (a single, a best-of): the same recording when the lengths agree (C116).
                reason = .otherAlbum(candidate.album ?? "")
            } else if let gap, gap > lengthTolerance {
                reason = .otherLength(Int(gap.rounded()))
            } else {
                reason = nil
            }
            return Weighed(song: candidate, reason: reason)
        }
        let sure = weighed.filter { $0.reason == nil }.map(\.song)
        if let best = sure.min(by: { order($0, $1, sourceAlbum: sourceAlbum, duration: song.duration) }) {
            return .sure(best, .sameSong)
        }
        // The closest of the close: the same version first, then the same album, then the length.
        let best = weighed.min { first, second in
            let a = closeness(first.reason), b = closeness(second.reason)
            if a != b { return a < b }
            return order(first.song, second.song, sourceAlbum: sourceAlbum, duration: song.duration)
        }!
        return .close(best.song, best.reason ?? .sameSong)
    }

    /// An album against what the server holds.
    public static func match(_ album: ImportedAlbum, in index: CatalogIndex) -> MatchVerdict<CatalogAlbum> {
        let candidates = index.albums(titleKey: ImportNames.albumKey(album.title))
        let marks = ImportNames.albumMarks(album.title)
        guard !ImportNames.artistKey(album.artist).isEmpty else {
            guard let best = candidates.first else { return .missing(.notOnServer) }
            return .close(best, .noArtistGiven)
        }
        let byArtist = candidates.filter { ImportNames.artistsMatch(album.artist, $0.artists) }
        guard !byArtist.isEmpty else {
            return .missing(index.knowsArtist(album.artist) ? .notOnServer : .artistNotOnServer)
        }
        // The same marks first; a deluxe or remastered edition is still the same album.
        if let exact = byArtist.first(where: { ImportNames.albumMarks($0.title) == marks }) {
            return .sure(exact, .sameAlbum)
        }
        let loose: Set<VersionMark> = [.edition, .remaster]
        if let edition = byArtist.first(where: { ImportNames.albumMarks($0.title).subtracting(loose) == marks.subtracting(loose) }) {
            return .sure(edition, .sameAlbum)
        }
        let other = byArtist[0]
        let mark = marks.symmetricDifference(ImportNames.albumMarks(other.title)).sorted { $0.rawValue < $1.rawValue }.first ?? .edition
        return .close(other, .otherVersion(mark))
    }

    /// An artist against what the server holds.
    public static func match(_ artist: ImportedArtist, in index: CatalogIndex) -> MatchVerdict<CatalogArtist> {
        if let same = index.artists(key: ImportNames.artistKey(artist.name)).first {
            return .sure(same, .sameName)
        }
        let parts = ImportNames.artistParts(artist.name)
        if parts.count > 1, let first = parts.first, let part = index.artists(key: first).first {
            return .close(part, .partOfName)
        }
        return .missing(.artistNotOnServer)
    }

    // MARK: - Ordering

    static func gapBetween(_ first: TimeInterval?, _ second: TimeInterval?) -> TimeInterval? {
        guard let first, let second, first > 0, second > 0 else { return nil }
        return abs(first - second)
    }

    /// The same album first, then the closest length, then the ID (so the answer never changes).
    static func order(_ first: CatalogSong, _ second: CatalogSong, sourceAlbum: String?, duration: TimeInterval?) -> Bool {
        let a = sourceAlbum != nil && first.album.map(ImportNames.albumKey) == sourceAlbum
        let b = sourceAlbum != nil && second.album.map(ImportNames.albumKey) == sourceAlbum
        if a != b { return a }
        let gapA = gapBetween(duration, first.duration) ?? .infinity
        let gapB = gapBetween(duration, second.duration) ?? .infinity
        if gapA != gapB { return gapA < gapB }
        return first.id < second.id
    }

    static func closeness(_ reason: MatchReason?) -> Int {
        switch reason {
        case .none: 0
        case .otherLength: 1
        case .otherAlbum: 2
        default: 3
        }
    }
}

/// What the matching works through: each distinct song, album and artist chosen, once.
public struct MatchWork: Sendable, Hashable {
    public var songs: [ImportedSong]
    public var albums: [ImportedAlbum]
    public var artists: [ImportedArtist]

    public init(songs: [ImportedSong] = [], albums: [ImportedAlbum] = [], artists: [ImportedArtist] = []) {
        var seenSongs = Set<ImportedSong>(), seenAlbums = Set<ImportedAlbum>(), seenArtists = Set<ImportedArtist>()
        self.songs = songs.filter { seenSongs.insert($0).inserted }
        self.albums = albums.filter { seenAlbums.insert($0).inserted }
        self.artists = artists.filter { seenArtists.insert($0).inserted }
    }

    public var count: Int { songs.count + albums.count + artists.count }
}

/// Every chosen item's result.
public struct MatchReport: Sendable, Hashable {
    public var songs: [ImportedSong: MatchVerdict<CatalogSong>] = [:]
    public var albums: [ImportedAlbum: MatchVerdict<CatalogAlbum>] = [:]
    public var artists: [ImportedArtist: MatchVerdict<CatalogArtist>] = [:]
    /// How many server searches were made, and how many couldn't be (no answer, or past the limit).
    public var searches = 0
    public var unchecked = 0

    public init() {}

    /// Each item against the index alone.
    public init(work: MatchWork, index: CatalogIndex) {
        for song in work.songs { songs[song] = ImportMatcher.match(song, in: index) }
        for album in work.albums { albums[album] = ImportMatcher.match(album, in: index) }
        for artist in work.artists { artists[artist] = ImportMatcher.match(artist, in: index) }
    }
}

/// The whole matching: the saved library first, then the server's search for what that leaves
/// missing or close, capped and paced.
public enum ImportMatching {
    /// At most this many searches in one matching; the rest stay as the saved library had them.
    public static let searchLimit = 1500
    /// Searches running at once.
    public static let searchWidth = 4

    public static func run(
        _ work: MatchWork,
        savedLibrary: CatalogIndex,
        search: (any ImportServerSearch)?,
        limit: Int = searchLimit,
        pause: Duration = .milliseconds(40),
        progress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async -> MatchReport {
        var report = MatchReport(work: work, index: savedLibrary)
        guard let search else { return report }

        enum Item: Sendable {
            case song(ImportedSong), album(ImportedAlbum), artist(ImportedArtist)
        }
        var unsettled: [Item] = []
        unsettled += work.songs.filter { !(report.songs[$0]?.isSure ?? false) }.map(Item.song)
        unsettled += work.albums.filter { !(report.albums[$0]?.isSure ?? false) }.map(Item.album)
        unsettled += work.artists.filter { !(report.artists[$0]?.isSure ?? false) }.map(Item.artist)
        let asked = Array(unsettled.prefix(limit))
        let skipped = unsettled.dropFirst(limit)
        await progress(0, asked.count)

        func query(_ item: Item) -> String {
            switch item {
            case .song(let song):
                [ImportNames.searchWords(song.title), ImportNames.firstArtistWords(song.artist)].filter { !$0.isEmpty }.joined(separator: " ")
            case .album(let album):
                [ImportNames.searchWords(album.title, isAlbum: true), ImportNames.firstArtistWords(album.artist)].filter { !$0.isEmpty }.joined(separator: " ")
            case .artist(let artist):
                ImportNames.words(ImportNames.fold(artist.name))
            }
        }

        func markUnchecked(_ item: Item) {
            switch item {
            case .song(let song): if report.songs[song]?.isMissing ?? true { report.songs[song] = .missing(.notChecked) }
            case .album(let album): if report.albums[album]?.isMissing ?? true { report.albums[album] = .missing(.notChecked) }
            case .artist(let artist): if report.artists[artist]?.isMissing ?? true { report.artists[artist] = .missing(.notChecked) }
            }
        }

        var index = savedLibrary
        var done = 0
        var next = 0
        await withTaskGroup(of: (Int, CatalogBatch?).self) { group in
            func start() -> Bool {
                guard next < asked.count, !Task.isCancelled else { return false }
                let position = next
                let words = query(asked[position])
                next += 1
                group.addTask {
                    guard !words.isEmpty else { return (position, CatalogBatch()) }
                    return (position, try? await search.search(words))
                }
                return true
            }
            for _ in 0..<searchWidth where start() {}
            while let (position, batch) = await group.next() {
                done += 1
                let item = asked[position]
                if let batch {
                    report.searches += 1
                    index.add(songs: batch.songs, albums: batch.albums, artists: batch.artists)
                    switch item {
                    case .song(let song): report.songs[song] = better(report.songs[song], ImportMatcher.match(song, in: index))
                    case .album(let album): report.albums[album] = better(report.albums[album], ImportMatcher.match(album, in: index))
                    case .artist(let artist): report.artists[artist] = better(report.artists[artist], ImportMatcher.match(artist, in: index))
                    }
                } else {
                    report.unchecked += 1
                    markUnchecked(item)
                }
                await progress(done, asked.count)
                try? await Task.sleep(for: pause)
                _ = start()
            }
        }
        for item in asked[next...] { report.unchecked += 1; markUnchecked(item) }
        for item in skipped { report.unchecked += 1; markUnchecked(item) }
        return report
    }

    static func better<T>(_ old: MatchVerdict<T>?, _ new: MatchVerdict<T>) -> MatchVerdict<T> {
        guard let old else { return new }
        return new.rank >= old.rank ? new : old
    }
}
