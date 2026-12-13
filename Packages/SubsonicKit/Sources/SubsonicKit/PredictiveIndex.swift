import Foundation

/// Search's guesses as the words are typed (N74, D300): the artists, albums and songs on the phone
/// whose names have words starting with the typed ones, in any order, from the first letter. Built
/// once from the library (off the main thread) and asked on every keystroke, so it keeps every name
/// as folded letters in one flat buffer and compares numbers, not strings.
///
/// Folding is `ArtistSpelling.foldedWords`'s: case, accents and punctuation ignored, "&" read "and".
/// Ranked by how well the name matches (the whole name, its start, the start of its words, a letter
/// or two off), then by the listener's own plays and favourites, then size, then A–Z.
public struct PredictiveIndex: Sendable {
    /// How well a name matches the words, best first.
    public enum Quality: Int, Sendable, Comparable {
        /// The whole name, as typed.
        case exact
        /// The name starts with the words, in order ("daniel ca" for "Daniel Caesar").
        case nameStart
        /// Every word starts a word of the name, in any order ("caes dan").
        case wordStart
        /// As `wordStart`, with a letter or two off in a word of 4 letters or more ("danil").
        case close
        /// A song's or album's artist holds the words, not its own title ("caesar" for "Blessed").
        case byArtist

        public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
    }

    /// The best guess shown at the top.
    public enum Guess: Sendable, Hashable {
        case artist(Artist), album(Album), song(Song)
    }

    public struct Prediction: Sendable, Hashable {
        public var artists: [Artist] = []
        public var albums: [Album] = []
        public var songs: [Song] = []
        public var guess: Guess?
        /// The best match among everything found, nil when nothing matched.
        public var bestQuality: Quality?

        public var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty }
        public var result: SearchResult { SearchResult(artists: artists, albums: albums, songs: songs) }
    }

    private enum Kind: UInt8 { case artist, album, song }

    private struct Entry: Sendable {
        var kind: Kind
        var item: Int32
        /// The name's words in `words`: `firstWord..<artistWord`; its artist's from there to `endWord`.
        var firstWord: Int32
        var artistWord: Int32
        var endWord: Int32
        /// Plays, favourites and recent plays together (`score(plays:starred:played:)`).
        var score: Double
        /// Albums for an artist, songs for an album.
        var size: Int32
    }

    private let artists: [Artist]
    private let albums: [Album]
    private let songs: [Song]
    private let entries: [Entry]
    /// Each word's letters in `letters`: start and count.
    private let wordStarts: [Int32]
    private let wordCounts: [Int32]
    private let letters: [UInt32]
    /// The entries holding a word that starts with a letter, and with two letters (`startKey`): every
    /// match needs such a word for each typed one, so only the fewest entries that could match are compared.
    private let byStart: [UInt64: [Int32]]
    /// Each entry's place when ranked by plays, size and A–Z alone (`rank`), and the entry at each place.
    private let rank: [Int32]
    private let byRank: [Int32]
    /// Each artist's songs (by ID, credits included) as places in `byRank`, most played first.
    private let songsByArtist: [String: [Int32]]

    public var count: Int { entries.count }

    /// `now` is for "played lately"; tests pin it.
    public init(artists: [Artist], albums: [Album], songs: [Song], now: Date = .now) {
        self.artists = artists
        self.albums = albums
        self.songs = songs

        // The listener's own listening, from what the library already holds: every song's play count,
        // last play and heart, summed by album and by artist.
        var albumScores: [String: Double] = [:]
        var artistScores: [String: Double] = [:]
        var songScores: [Double] = []
        songScores.reserveCapacity(songs.count)
        for song in songs {
            let score = Self.score(plays: song.playCount ?? 0, starred: song.starred, played: song.played, now: now)
            songScores.append(score)
            guard score > 0 else { continue }
            if let albumID = song.albumID { albumScores[albumID, default: 0] += score }
            var credited = Set<String>()
            if let artistID = song.artistID { credited.insert(artistID) }
            for credit in song.artists ?? [] { credited.insert(credit.id) }
            for id in credited { artistScores[id, default: 0] += score }
        }

        var entries: [Entry] = []
        entries.reserveCapacity(artists.count + albums.count + songs.count)
        var wordStarts: [Int32] = []
        var wordCounts: [Int32] = []
        var letters: [UInt32] = []
        var sortNames: [String] = []
        var byStart: [UInt64: [Int32]] = [:]
        // Words repeat (artist names under every song): each distinct text is folded once.
        var folded: [String: [[UInt32]]] = [:]

        func addWords(of text: String) {
            let words: [[UInt32]]
            if let known = folded[text] {
                words = known
            } else {
                words = ArtistSpelling.foldedWords(text).map { $0.unicodeScalars.map(\.value) }
                folded[text] = words
            }
            for word in words {
                wordStarts.append(Int32(letters.count))
                wordCounts.append(Int32(word.count))
                letters += word
            }
        }

        func add(_ kind: Kind, _ item: Int, name: String, artist: String?, score: Double, size: Int) {
            let first = Int32(wordStarts.count)
            addWords(of: name)
            let artistWord = Int32(wordStarts.count)
            if let artist { addWords(of: artist) }
            let end = Int32(wordStarts.count)
            var keys = Set<UInt64>()
            for w in Int(first)..<Int(end) where wordCounts[w] > 0 {
                let start = Int(wordStarts[w])
                keys.insert(Self.startKey(letters[start], nil))
                if wordCounts[w] > 1 { keys.insert(Self.startKey(letters[start], letters[start + 1])) }
            }
            for key in keys { byStart[key, default: []].append(Int32(entries.count)) }
            entries.append(Entry(
                kind: kind, item: Int32(item), firstWord: first, artistWord: artistWord,
                endWord: end, score: score, size: Int32(size)
            ))
            sortNames.append(name.lowercased())
        }

        for (i, artist) in artists.enumerated() {
            add(.artist, i, name: artist.name, artist: nil, score: artistScores[artist.id] ?? 0, size: artist.albumCount ?? 0)
        }
        for (i, album) in albums.enumerated() {
            let score = (albumScores[album.id] ?? 0) + (album.starred ? Self.starredWeight : 0)
            add(.album, i, name: album.name, artist: album.artist, score: score, size: album.songCount ?? 0)
        }
        for (i, song) in songs.enumerated() {
            add(.song, i, name: song.title, artist: song.artist, score: songScores[i], size: 0)
        }
        // Plays first, then size, then A–Z: worked out once here, so a keystroke sorts plain numbers.
        let byRank = entries.indices.sorted { a, b in
            let ea = entries[a], eb = entries[b]
            if ea.score != eb.score { return ea.score > eb.score }
            if ea.size != eb.size { return ea.size > eb.size }
            if sortNames[a] != sortNames[b] { return sortNames[a] < sortNames[b] }
            return a < b
        }
        var rank = [Int32](repeating: 0, count: entries.count)
        for (place, entry) in byRank.enumerated() { rank[entry] = Int32(place) }
        self.entries = entries
        self.wordStarts = wordStarts
        self.wordCounts = wordCounts
        self.letters = letters
        self.byStart = byStart
        self.rank = rank
        self.byRank = byRank.map(Int32.init)
        var songsByArtist: [String: [Int32]] = [:]
        let firstSong = artists.count + albums.count
        for (i, song) in songs.enumerated() {
            var credited = Set<String>()
            if let artistID = song.artistID { credited.insert(artistID) }
            for credit in song.artists ?? [] { credited.insert(credit.id) }
            for id in credited { songsByArtist[id, default: []].append(rank[firstSong + i]) }
        }
        for id in songsByArtist.keys { songsByArtist[id]!.sort() }
        self.songsByArtist = songsByArtist
    }

    static let starredWeight = 5.0

    /// A word's first letter, or its first two, as one key of `byStart`.
    static func startKey(_ first: UInt32, _ second: UInt32?) -> UInt64 {
        UInt64(first) << 32 | UInt64(second ?? UInt32.max)
    }

    /// A song's weight: its plays, a heart worth 5 plays, and up to 5 more for a play in the last weeks.
    static func score(plays: Int, starred: Bool, played: Date?, now: Date) -> Double {
        var score = Double(max(plays, 0))
        if starred { score += starredWeight }
        if let played {
            let days = now.timeIntervalSince(played) / 86_400
            if days < 14 { score += 5 } else if days < 60 { score += 2 }
        }
        return score
    }

    /// The guesses for `query`: at most `artistLimit` artists, `albumLimit` albums, `songLimit` songs.
    public func predict(_ query: String, artistLimit: Int = 10, albumLimit: Int = 10, songLimit: Int = 20) -> Prediction {
        let typed = ArtistSpelling.foldedWords(query).map { $0.unicodeScalars.map(\.value) }
        guard !typed.isEmpty, !entries.isEmpty else { return Prediction() }
        let joined = typed.flatMap { $0 }

        // Every match needs, for each typed word, a word starting with its first two letters (its first
        // letter where one may be off): only the entries of the smallest such list are compared. A name
        // the words run through without spaces ("jay z" for "Jay-Z") only needs the first word's letter,
        // so those entries are looked at for that alone.
        func bucket(exactOnly: Bool) -> (key: UInt64, entries: [Int32]) {
            var best: (key: UInt64, entries: [Int32])?
            for word in typed {
                let fuzzy = !exactOnly && Matcher.allowedEdits(word.count) != nil
                let key = Self.startKey(word[0], fuzzy || word.count < 2 ? nil : word[1])
                let entries = byStart[key] ?? []
                if best == nil || entries.count < best!.entries.count { best = (key, entries) }
            }
            return best!
        }
        let runKey = typed.count > 1 ? Self.startKey(joined[0], joined[1]) : 0
        let runCandidates = typed.count > 1 ? byStart[runKey] ?? [] : []

        // Each hit as one number: the match, the letters off, then the entry's place (`rank`), so
        // sorting the numbers ranks the hits.
        var hits: [[UInt64]] = [[], [], []]
        let limits = [artistLimit, albumLimit, songLimit]
        letters.withUnsafeBufferPointer { letters in
            wordStarts.withUnsafeBufferPointer { starts in
                wordCounts.withUnsafeBufferPointer { counts in
                    entries.withUnsafeBufferPointer { entries in
                        rank.withUnsafeBufferPointer { rank in
                            var matcher = Matcher(letters: letters, starts: starts, counts: counts, typed: typed, joined: joined)
                            func scan(_ kinds: Set<Kind>) {
                                let all = kinds.count == 3
                                let (key, candidates) = bucket(exactOnly: !matcher.allowsClose)
                                for index in candidates {
                                    let entry = entries[Int(index)]
                                    guard all || kinds.contains(entry.kind), let (quality, edits) = matcher.match(entry) else { continue }
                                    hits[Int(entry.kind.rawValue)].append(Self.key(quality, edits, rank[Int(index)]))
                                }
                                guard key != runKey else { return }
                                for index in runCandidates {
                                    let entry = entries[Int(index)]
                                    guard all || kinds.contains(entry.kind), !matcher.hasWord(startingWith: key, entry),
                                          let whole = matcher.runsThrough(Int(entry.firstWord)..<Int(entry.artistWord)) else { continue }
                                    hits[Int(entry.kind.rawValue)].append(Self.key(whole ? .exact : .close, whole ? 0 : 1, rank[Int(index)]))
                                }
                            }
                            // Exact starts first. A letter off ranks under every exact start, so it is only
                            // looked for where those don't fill the list.
                            matcher.allowsClose = false
                            scan([.artist, .album, .song])
                            let short = Set([Kind.artist, .album, .song].filter { kind in
                                let i = Int(kind.rawValue)
                                return hits[i].count(where: { Self.quality($0) <= .wordStart }) < limits[i]
                            })
                            guard !short.isEmpty, typed.contains(where: { Matcher.allowedEdits($0.count) != nil }) else { return }
                            for kind in short { hits[Int(kind.rawValue)] = [] }
                            matcher.allowsClose = true
                            scan(short)
                        }
                    }
                }
            }
        }
        let artistHits = hits[0], albumHits = hits[1], songHits = hits[2]

        let topArtists = top(artistHits, artistLimit)
        let topAlbums = top(albumHits, albumLimit)
        let topSongs = top(songHits, songLimit)
        var prediction = Prediction(
            artists: topArtists.map { artists[item($0)] },
            albums: topAlbums.map { albums[item($0)] },
            songs: topSongs.map { songs[item($0)] }
        )
        let artistQuality = topArtists.first.map(Self.quality)
        let albumQuality = topAlbums.first.map(Self.quality)
        let songQuality = topSongs.first.map(Self.quality)
        prediction.bestQuality = [artistQuality, albumQuality, songQuality].compactMap { $0 }.min()
        // The top artist, unless an album or song matches better (an album before a song).
        if let artistQuality, artistQuality <= prediction.bestQuality! {
            let artist = prediction.artists[0]
            prediction.guess = .artist(artist)
            // The guessed artist's own songs lead, most played first, then the other matches (the
            // owner's choice, D300).
            let own = (songsByArtist[artist.id] ?? []).prefix(songLimit).map { songs[item(UInt64($0))] }
            let ownIDs = Set(own.map(\.id))
            prediction.songs = Array((own + prediction.songs.filter { !ownIDs.contains($0.id) }).prefix(songLimit))
        } else if let albumQuality, albumQuality <= (songQuality ?? albumQuality) {
            prediction.guess = .album(prediction.albums[0])
        } else if !prediction.songs.isEmpty {
            prediction.guess = .song(prediction.songs[0])
        }
        return prediction
    }

    private static func key(_ quality: Quality, _ edits: Int, _ rank: Int32) -> UInt64 {
        UInt64(quality.rawValue) << 56 | UInt64(min(edits, 255)) << 48 | UInt64(rank)
    }

    private static func quality(_ key: UInt64) -> Quality { Quality(rawValue: Int(key >> 56))! }

    private func item(_ key: UInt64) -> Int { Int(entries[Int(byRank[Int(key & 0xFFFF_FFFF)])].item) }

    /// The best `limit` hits: match, then fewer letters off, then plays, size and A–Z.
    private func top(_ hits: [UInt64], _ limit: Int) -> [UInt64] {
        guard limit > 0, !hits.isEmpty else { return [] }
        return Array(hits.sorted().prefix(limit))
    }

    /// The typed words against one entry's words.
    private struct Matcher {
        let letters: UnsafeBufferPointer<UInt32>
        let starts: UnsafeBufferPointer<Int32>
        let counts: UnsafeBufferPointer<Int32>
        let typed: [[UInt32]]
        let joined: [UInt32]
        /// Whether a letter or two off is forgiven (`closeStart`).
        var allowsClose = true

        /// The entry has a word starting as `key` says (`PredictiveIndex.startKey`).
        func hasWord(startingWith key: UInt64, _ entry: Entry) -> Bool {
            for w in Int(entry.firstWord)..<Int(entry.endWord) where counts[w] > 0 {
                let start = Int(starts[w])
                let second = counts[w] > 1 ? letters[start + 1] : nil
                if PredictiveIndex.startKey(letters[start], nil) == key || PredictiveIndex.startKey(letters[start], second) == key {
                    return true
                }
            }
            return false
        }

        func match(_ entry: Entry) -> (Quality, Int)? {
            let first = Int(entry.firstWord), artist = Int(entry.artistWord), end = Int(entry.endWord)
            // Each typed word against the name's words, and where the name has none, its artist's.
            var nameEdits = 0, allEdits = 0, inName = true
            for word in typed {
                if let edits = bestStart(word, first..<artist) {
                    nameEdits += edits
                    allEdits += edits
                    if edits == 0 { continue }
                    if end > artist, bestStart(word, artist..<end) == 0 { allEdits -= edits }
                } else if end > artist, let edits = bestStart(word, artist..<end) {
                    inName = false
                    allEdits += edits
                } else {
                    // A name the words run through without its spaces or punctuation ("jay z" for "Jay-Z").
                    if typed.count > 1, let whole = runsThrough(first..<artist) { return whole ? (.exact, 0) : (.close, 1) }
                    return nil
                }
            }
            if inName {
                if nameEdits == 0, let whole = nameStart(first..<artist) { return (whole ? .exact : .nameStart, 0) }
                return (nameEdits == 0 ? .wordStart : .close, nameEdits)
            }
            // A song or album by the artist typed, or its title and artist together ("blessed caesar").
            return (.byArtist, allEdits)
        }

        /// The fewest letters off for `word` to start a word in `range`: 0 when it starts one as typed.
        private func bestStart(_ word: [UInt32], _ range: Range<Int>) -> Int? {
            let lead = word[0], length = Int32(word.count)
            for w in range where counts[w] >= length && letters[Int(starts[w])] == lead && startsWith(w, word) {
                return 0
            }
            guard allowsClose, let allowed = Self.allowedEdits(word.count) else { return nil }
            var best: Int?
            for w in range where counts[w] > 0 && letters[Int(starts[w])] == lead {
                if let off = closeStart(w, word, allowed: best.map { $0 - 1 } ?? allowed) {
                    best = off
                    if off == 1 { break }
                }
            }
            return best
        }

        /// The typed words start the name's words in order from its first ("dan c" for "Daniel
        /// Caesar"): true when they are the whole name, nil when they don't start it.
        private func nameStart(_ range: Range<Int>) -> Bool? {
            guard range.count >= typed.count else { return nil }
            var whole = range.count == typed.count
            for (k, word) in typed.enumerated() {
                let w = range.lowerBound + k
                guard startsWith(w, word) else { return nil }
                if Int(counts[w]) != word.count { whole = false }
            }
            return whole
        }

        /// The name's letters, read without spaces, start with the typed letters and they end in its
        /// last word ("jay z", "ac d"): true when they are all of them. Nil otherwise, so "dan c" doesn't
        /// run into "Dance Gavin Dance". A run that isn't the whole name ranks as a letter off ("dan c"
        /// for "Dance" stays under the names with a word starting "c").
        func runsThrough(_ range: Range<Int>) -> Bool? {
            var position = 0
            for w in range {
                let start = Int(starts[w]), count = Int(counts[w])
                for i in 0..<count {
                    if position == joined.count { return w == range.upperBound - 1 ? false : nil }
                    if letters[start + i] != joined[position] { return nil }
                    position += 1
                }
            }
            return position == joined.count ? true : nil
        }

        private func startsWith(_ w: Int, _ word: [UInt32]) -> Bool {
            let count = Int(counts[w])
            guard count >= word.count else { return false }
            let start = Int(starts[w])
            for i in word.indices where letters[start + i] != word[i] { return false }
            return true
        }

        /// `word` starts word `w` with one letter added, dropped, changed or two swapped, the first
        /// letters agreeing: the common case of `closeStart`, without its table.
        private func oneOff(_ w: Int, _ word: [UInt32]) -> Bool {
            let start = Int(starts[w]), count = Int(counts[w])
            guard count > 0, letters[start] == word[0] else { return false }
            // The first letter that differs, or where the name word ends.
            var i = 1
            while i < word.count, i < count, letters[start + i] == word[i] { i += 1 }
            if i == word.count { return false }
            /// The typed letters from `typedFrom` are the name word's from `nameFrom` on.
            func rest(_ typedFrom: Int, _ nameFrom: Int) -> Bool {
                guard nameFrom + (word.count - typedFrom) <= count else { return false }
                var t = typedFrom, n = start + nameFrom
                while t < word.count {
                    if letters[n] != word[t] { return false }
                    t += 1
                    n += 1
                }
                return true
            }
            if i == count { return i + 1 == word.count }
            if rest(i + 1, i + 1) || rest(i, i + 1) || rest(i + 1, i) { return true }
            return i + 1 < word.count && i + 1 < count && word[i] == letters[start + i + 1]
                && word[i + 1] == letters[start + i] && rest(i + 2, i + 2)
        }

        /// From 4 typed letters one may be off, from 9 two.
        static func allowedEdits(_ letters: Int) -> Int? {
            switch letters {
            case ..<4: nil
            case ..<9: 1
            default: 2
            }
        }

        /// The fewest letters added, dropped, changed or swapped for `word` to start word `w`, when
        /// at most `allowed` and the first letters agree (a typo rarely sits in the first letter, and
        /// checking it keeps this cheap); nil otherwise.
        private func closeStart(_ w: Int, _ word: [UInt32], allowed: Int) -> Int? {
            guard allowed > 0 else { return nil }
            if allowed == 1 { return oneOff(w, word) ? 1 : nil }
            let start = Int(starts[w])
            let count = min(Int(counts[w]), word.count + allowed)
            guard count >= word.count - allowed, count > 0, letters[start] == word[0] else { return nil }
            // Rows over the typed letters, columns over the name word's first `count` letters; the
            // answer is the last row's best, so the name word may run on past the typed letters.
            let width = count + 1
            return withUnsafeTemporaryAllocation(of: Int.self, capacity: width * 3) { buffer -> Int? in
                var beforeLast = buffer.baseAddress!
                var last = beforeLast + width
                var row = last + width
                for j in 0..<width { last[j] = j; beforeLast[j] = 0 }
                for i in 1...word.count {
                    row[0] = i
                    var rowBest = i
                    for j in 1..<width {
                        let b = letters[start + j - 1]
                        let change = word[i - 1] == b ? 0 : 1
                        var value = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + change)
                        if i > 1, j > 1, word[i - 1] == letters[start + j - 2], word[i - 2] == b {
                            value = min(value, beforeLast[j - 2] + 1)
                        }
                        row[j] = value
                        rowBest = min(rowBest, value)
                    }
                    if rowBest > allowed { return nil }
                    (beforeLast, last, row) = (last, row, beforeLast)
                }
                var best = Int.max
                for j in 0..<width { best = min(best, last[j]) }
                return best <= allowed ? best : nil
            }
        }
    }
}
