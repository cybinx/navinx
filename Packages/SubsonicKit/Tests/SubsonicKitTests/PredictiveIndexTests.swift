import Foundation
import Testing
@testable import SubsonicKit

@Suite struct PredictiveIndexTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var artists: [Artist] {
        [
            Artist(id: "a1", name: "Daniel Caesar", albumCount: 3),
            Artist(id: "a2", name: "Dance Gavin Dance", albumCount: 9),
            Artist(id: "a3", name: "Danny Brown", albumCount: 5),
            Artist(id: "a4", name: "Lana Del Rey", albumCount: 8),
            Artist(id: "a5", name: "Simon & Garfunkel", albumCount: 2),
            Artist(id: "a6", name: "Jay-Z", albumCount: 12),
            Artist(id: "a7", name: "Beyoncé", albumCount: 7),
        ]
    }

    private var albums: [Album] {
        [
            Album(id: "b1", name: "Freudian", artist: "Daniel Caesar", artistID: "a1", songCount: 10),
            Album(id: "b2", name: "Mantis", artist: "Dance Gavin Dance", artistID: "a2", songCount: 12),
            Album(id: "b3", name: "Blessed Days", artist: "Lana Del Rey", artistID: "a4", songCount: 3),
        ]
    }

    private var songs: [Song] {
        [
            Song(id: "s1", title: "Blessed", albumID: "b1", artist: "Daniel Caesar", artistID: "a1", playCount: 3),
            Song(id: "s2", title: "Get You", albumID: "b1", artist: "Daniel Caesar", artistID: "a1", playCount: 40),
            Song(id: "s3", title: "Dancing Queen", albumID: "b2", artist: "Dance Gavin Dance", artistID: "a2"),
            Song(id: "s4", title: "Video Games", albumID: "b3", artist: "Lana Del Rey", artistID: "a4", starred: true),
        ]
    }

    private func index() -> PredictiveIndex { PredictiveIndex(artists: artists, albums: albums, songs: songs, now: now) }

    private func artistNames(_ query: String) -> [String] { index().predict(query).artists.map(\.name) }

    @Test func wordStartsInAnyOrder() {
        #expect(artistNames("dan c") == ["Daniel Caesar"])
        #expect(artistNames("caes") == ["Daniel Caesar"])
        #expect(artistNames("caesar dan") == ["Daniel Caesar"])
        #expect(artistNames("del") == ["Lana Del Rey"])
        // Folding as ArtistSpelling: accents, "&" and punctuation.
        #expect(artistNames("beyonce") == ["Beyoncé"])
        #expect(artistNames("simon and g") == ["Simon & Garfunkel"])
        #expect(artistNames("jay z") == ["Jay-Z"])
        #expect(artistNames("xyz").isEmpty)
    }

    @Test func fromTheFirstLetter() {
        let found = artistNames("d")
        // The names starting with "d" first (Daniel Caesar's plays first), then "Lana Del Rey".
        #expect(found == ["Daniel Caesar", "Dance Gavin Dance", "Danny Brown", "Lana Del Rey"])
    }

    @Test func closeFromFourLetters() {
        #expect(artistNames("danil") == ["Daniel Caesar"])
        #expect(artistNames("daniel cesar") == ["Daniel Caesar"])
        // Under 4 letters nothing is forgiven.
        #expect(artistNames("dsn").isEmpty)
        // A close one comes after every exact start.
        #expect(index().predict("dann").artists.map(\.name) == ["Danny Brown", "Daniel Caesar", "Dance Gavin Dance"])
        #expect(index().predict("danil").bestQuality == .close)
    }

    @Test func rankedByMatchThenPlays() {
        let index = index()
        // Both start with "dan": Daniel Caesar's 43 plays over Dance Gavin Dance's albums.
        #expect(index.predict("dan").artists.map(\.name).first == "Daniel Caesar")
        // Songs by plays: "Get You" (40) before "Blessed" (3).
        #expect(index.predict("daniel").songs.map(\.title) == ["Get You", "Blessed"])
        // The guessed artist's own songs lead, most played first, then the titles that match.
        #expect(index.predict("dan").songs.map(\.title) == ["Get You", "Blessed", "Dancing Queen"])
        // A title matched on its own.
        #expect(index.predict("v").songs.map(\.title) == ["Video Games"])
        // The whole name before its start, before a word inside it.
        #expect(index.predict("blessed").songs.map(\.title).first == "Blessed")
        #expect(index.predict("blessed").albums.map(\.name) == ["Blessed Days"])
    }

    @Test func theGuess() {
        let index = index()
        #expect(index.predict("d").guess == .artist(artists[0]))
        #expect(index.predict("dan c").guess == .artist(artists[0]))
        // No artist matches "freud": the album.
        #expect(index.predict("freud").guess == .album(albums[0]))
        // The song's whole title beats the album's start.
        #expect(index.predict("blessed").guess == .song(songs[0]))
        #expect(index.predict("").guess == nil)
    }

    /// About 8,000 songs: every keystroke under 16 ms (a frame), measured once.
    @Test func fastOnABigLibrary() {
        var generator = SeededGenerator(seed: 7)
        let syllables = ["da", "ni", "el", "cae", "sar", "lo", "ve", "ma", "ri", "on", "ke", "ndr", "ick", "la", "mar", "so", "ul", "be", "at", "tle"]
        func name(_ words: Int) -> String {
            (0..<words).map { _ in (0..<Int.random(in: 2...4, using: &generator)).map { _ in syllables.randomElement(using: &generator)! }.joined().capitalized }
                .joined(separator: " ")
        }
        let artists = (0..<600).map { Artist(id: "a\($0)", name: name(Int.random(in: 1...3, using: &generator)), albumCount: Int.random(in: 1...10, using: &generator)) }
        let albums = (0..<800).map { i in
            let artist = artists[i % artists.count]
            return Album(id: "b\(i)", name: name(Int.random(in: 1...4, using: &generator)), artist: artist.name, artistID: artist.id, songCount: 10)
        }
        let songs = (0..<8_000).map { i in
            let album = albums[i % albums.count]
            return Song(id: "s\(i)", title: name(Int.random(in: 1...5, using: &generator)), albumID: album.id, artist: album.artist, artistID: album.artistID, playCount: Int.random(in: 0...50, using: &generator))
        }
        let built = ContinuousClock().measure { _ = PredictiveIndex(artists: artists, albums: albums, songs: songs) }
        let index = PredictiveIndex(artists: artists, albums: albums, songs: songs)
        var slowest = Duration.zero
        for query in ["d", "da", "dan", "dani", "danie", "daniel", "daniel c", "daniel cae", "danil", "danil caesr", "l", "lo", "love ma"] {
            // The best of three, so a moment the simulator spends elsewhere isn't counted.
            let time = (0..<3).map { _ in ContinuousClock().measure { _ = index.predict(query) } }.min()!
            slowest = max(slowest, time)
        }
        print("PredictiveIndex: \(index.count) entries, built in \(built), slowest keystroke \(slowest)")
        // A frame in an optimised build (about 0.4 ms measured); a Debug build runs this loop ~40× slower
        // (15–17 ms) and guesses off the main thread, so two frames there.
        #expect(slowest < .milliseconds(_isDebugAssertConfiguration() ? 32 : 16))
    }
}

/// A repeatable random source for the big library.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
