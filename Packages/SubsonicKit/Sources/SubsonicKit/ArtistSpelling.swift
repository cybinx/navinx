import Foundation

/// Artists whose names are a letter or two off the words searched (C106, D283). Navidrome's search
/// matches exact letters only, so "Daniel Cesar" finds nothing; the app compares the words with the
/// full artist list it keeps, ignoring case, accents and punctuation.
public enum ArtistSpelling {
    /// One close artist, and how many letters the words were off its name.
    public struct Match: Sendable, Hashable {
        public var artist: Artist
        public var edits: Int
    }

    /// The closest artists first, at most `limit`. A name the words already appear in, as typed, is
    /// left out: the server's own search finds it.
    ///
    /// The words are compared with every run of whole words in a name ("Cesar" with "Caesar" in
    /// "Daniel Caesar"), spaces ignored. Allowed: no letter off under 5 letters (only accents and
    /// punctuation forgiven), one from 5 letters, two from 9. A swap of two letters counts as one.
    public static func closeMatches(for query: String, in artists: [Artist], limit: Int = 3) -> [Match] {
        let words = foldedWords(query)
        let letters = Array(words.joined())
        guard let allowed = allowedEdits(letters: letters.count), limit > 0 else { return [] }
        let plainQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var found: [(match: Match, wholeName: Bool)] = []
        for artist in artists {
            if artist.name.lowercased().contains(plainQuery) { continue }
            let nameWords = foldedWords(artist.name).map(Array.init)
            var best: (edits: Int, wholeName: Bool)?
            for start in nameWords.indices {
                var span: [Character] = []
                for end in start..<nameWords.count {
                    span += nameWords[end]
                    if span.count > letters.count + allowed { break }
                    if span.count < letters.count - allowed { continue }
                    let cap = best.map { min($0.edits, allowed) } ?? allowed
                    guard let edits = distance(letters, span, atMost: cap) else { continue }
                    let wholeName = start == 0 && end == nameWords.count - 1
                    if best == nil || edits < best!.edits || (edits == best!.edits && wholeName) {
                        best = (edits, wholeName)
                    }
                }
            }
            if let best { found.append((Match(artist: artist, edits: best.edits), best.wholeName)) }
        }
        // Fewest letters off; then a whole name over part of one; then the artist with more albums.
        found.sort { a, b in
            if a.match.edits != b.match.edits { return a.match.edits < b.match.edits }
            if a.wholeName != b.wholeName { return a.wholeName }
            let albumsA = a.match.artist.albumCount ?? 0, albumsB = b.match.artist.albumCount ?? 0
            if albumsA != albumsB { return albumsA > albumsB }
            return a.match.artist.name.lowercased() < b.match.artist.name.lowercased()
        }
        return Array(found.prefix(limit).map(\.match))
    }

    /// How many letters may be off for words of this many letters; nil for nothing to compare.
    static func allowedEdits(letters: Int) -> Int? {
        switch letters {
        case 0: nil
        case ..<5: 0
        case ..<9: 1
        default: 2
        }
    }

    /// The words of `text` in lower case without accents; "&" reads "and", other punctuation is dropped.
    public static func foldedWords(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var words: [String] = []
        var word = ""
        for character in folded {
            if character.isLetter || character.isNumber {
                word.append(character)
            } else if character.isWhitespace || character == "&" {
                if !word.isEmpty { words.append(word) }
                word = ""
                if character == "&" { words.append("and") }
            }
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    /// The letters added, dropped, changed or swapped to turn `a` into `b`, or nil past `limit`.
    static func distance(_ a: [Character], _ b: [Character], atMost limit: Int) -> Int? {
        if abs(a.count - b.count) > limit { return nil }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var beforeLast = [Int](repeating: 0, count: b.count + 1)
        var last = Array(0...b.count)
        var row = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            row[0] = i
            var rowBest = row[0]
            for j in 1...b.count {
                let change = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + change)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, beforeLast[j - 2] + 1)
                }
                row[j] = value
                rowBest = min(rowBest, value)
            }
            if rowBest > limit { return nil }
            (beforeLast, last, row) = (last, row, beforeLast)
        }
        return last[b.count] <= limit ? last[b.count] : nil
    }
}
