import Testing
@testable import SubsonicKit

@Suite struct ArtistSpellingTests {
    private let library = [
        Artist(id: "1", name: "Daniel Caesar", albumCount: 3),
        Artist(id: "2", name: "Beyoncé", albumCount: 8),
        Artist(id: "3", name: "AC/DC", albumCount: 5),
        Artist(id: "4", name: "Kendrick Lamar", albumCount: 6),
        Artist(id: "5", name: "Sade", albumCount: 4),
        Artist(id: "6", name: "Simon & Garfunkel", albumCount: 2),
        Artist(id: "7", name: "The Beatles", albumCount: 12),
        Artist(id: "8", name: "SZA", albumCount: 2),
    ]

    private func names(_ query: String) -> [String] {
        ArtistSpelling.closeMatches(for: query, in: library).map(\.artist.name)
    }

    @Test func aLetterOrTwoOff() {
        #expect(names("Daniel Cesar") == ["Daniel Caesar"])
        #expect(names("daniel ceasar") == ["Daniel Caesar"])
        #expect(names("Cesar") == ["Daniel Caesar"])
        #expect(names("kendrik") == ["Kendrick Lamar"])
        #expect(names("beatls") == ["The Beatles"])
    }

    @Test func accentsAndPunctuationIgnored() {
        #expect(names("beyonce") == ["Beyoncé"])
        #expect(names("acdc") == ["AC/DC"])
        #expect(names("simon and garfunkel") == ["Simon & Garfunkel"])
    }

    @Test func noFalseHitsOnShortQueries() {
        #expect(names("sada").isEmpty)
        #expect(names("sia").isEmpty)
        #expect(names("ab").isEmpty)
        #expect(names("").isEmpty)
        #expect(names("   ").isEmpty)
    }

    @Test func namesTheServerFindsAreLeftOut() {
        #expect(names("Daniel Caesar").isEmpty)
        #expect(names("sade").isEmpty)
        #expect(names("beatles").isEmpty)
    }

    @Test func tooFarOffFindsNothing() {
        #expect(names("Danny Seizure").isEmpty)
        #expect(names("kendall").isEmpty)
    }

    @Test func closestFirstThenMoreAlbums() {
        let artists = [
            Artist(id: "a", name: "Adela", albumCount: 1),
            Artist(id: "e", name: "Adele", albumCount: 9),
            Artist(id: "x", name: "Adelita", albumCount: 20),
        ]
        let found = ArtistSpelling.closeMatches(for: "adeli", in: artists)
        #expect(found.map(\.artist.id) == ["e", "a"])
        #expect(found.first?.edits == 1)
        #expect(ArtistSpelling.closeMatches(for: "adeli", in: artists, limit: 1).count == 1)
    }

    @Test func distanceCountsASwapAsOne() {
        #expect(ArtistSpelling.distance(Array("caesar"), Array("caeasr"), atMost: 2) == 1)
        #expect(ArtistSpelling.distance(Array("abc"), Array("xyz"), atMost: 2) == nil)
    }
}
