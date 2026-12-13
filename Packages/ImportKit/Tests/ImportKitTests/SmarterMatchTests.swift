import Foundation
import Testing
@testable import ImportKit

// C116: the cases behind "songs on the server still show as missing", made up in the shapes the owner's
// own list had (files added to a playlist by hand, a song's single or best-of copy, a copy's extra words).

private enum Shelf {
    static let anchor = CatalogSong(id: "s1", title: "Anchor", artists: ["Juno Park"], album: "Rope", duration: 150)
    static let tide = CatalogSong(id: "s2", title: "Low Tide", artists: ["The Quiet Fields"], album: "Best Of", duration: 180)
    static let harbourLive = CatalogSong(id: "s3", title: "Harbour (Live)", artists: ["The Quiet Fields"], album: "Live", duration: 240)
    static let credits = CatalogSong(
        id: "s4", title: "Glass Rooms", artists: ["Mara Vell \u{2022} Writer One \u{2022} Writer Two"], album: "Glass", duration: 201
    )
    static let lights = CatalogSong(id: "s5", title: "Harbour Lights (Remix)", artists: ["Juno Park"], album: "Mixes", duration: 260)

    static var index: CatalogIndex {
        CatalogIndex(songs: [anchor, tide, harbourLive, credits, lights], artists: [
            CatalogArtist(id: "r1", name: "Juno Park"), CatalogArtist(id: "r2", name: "The Quiet Fields"),
        ])
    }

    static func match(_ title: String, _ artist: String, album: String? = nil, duration: TimeInterval? = nil) -> MatchVerdict<CatalogSong> {
        ImportMatcher.match(ImportedSong(title: title, artist: artist, album: album, duration: duration), in: index)
    }
}

@Suite struct CopyNameTests {
    @Test func aCopysExtraPartsGo() {
        let plain = ImportNames.titleKey("Paper Lanterns")
        #expect(ImportNames.titleKey("Paper Lanterns (Official Audio)") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns [Official Music Video]") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns [HQ]") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns (Prod. by @someone)") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns - Single Version") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns - Album Version") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns - Original Mix") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns - From \u{201C}The Long Film\u{201D}") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns - From The Motion Picture Soundtrack") == plain)
        #expect(ImportNames.titleKey("Paper Lanterns (w/ Juno Park)") == plain)
    }

    @Test func aPartThatNamesAnotherCutStays() {
        let plain = ImportNames.titleKey("Paper Lanterns")
        #expect(ImportNames.titleKey("Paper Lanterns - Solo Version") != plain)
        #expect(ImportNames.titleKey("Paper Lanterns - Mini Version") != plain)
        #expect(ImportNames.titleMarks("Paper Lanterns (Extended Edit)") == [.edit])
        #expect(ImportNames.titleMarks("Paper Lanterns - Live Video") == [.live])
    }

    @Test func theLooseKeyAndTheSearchDropACopysWords() {
        #expect(ImportNames.looseTitleKey("ANCHOR SNIPPET (EXTENDED EDIT)") == ImportNames.looseTitleKey("Anchor"))
        #expect(ImportNames.looseTitleKey("Anchor HQ") == "anchor")
        #expect(ImportNames.searchWords("Anchor SNIPPET (EXTENDED EDIT) (Prod. @someone & another)") == "anchor")
        #expect(ImportNames.searchWords("Video Girl") == "girl")
        // A title of nothing but such words keeps them, so the search still has something to ask.
        #expect(ImportNames.searchWords("Official") == "official")
    }

    @Test func creditsJoinedByBulletsAreSplit() {
        #expect(ImportNames.artistsMatch("Mara Vell", ["Mara Vell \u{2022} Writer One"]))
        #expect(ImportNames.artistsMatch("Juno Park vs. Mara Vell", ["Mara Vell"]))
    }

    @Test func anArtistAtTheStartOfATitle() {
        let known: (String) -> Bool = { ImportNames.artistKey($0) == "junopark" }
        #expect(ImportNames.splitArtist(fromTitle: "Juno Park - ANCHOR (Official Audio)", isArtist: known)?.title == "anchor (official audio)")
        #expect(ImportNames.splitArtist(fromTitle: "juno park anchor (prod. someone)", isArtist: known)?.title == "anchor (prod. someone)")
        #expect(ImportNames.splitArtist(fromTitle: "Juno Park", isArtist: known) == nil)
        #expect(ImportNames.splitArtist(fromTitle: "Mara Vell - Anchor", isArtist: known) == nil)
    }
}

@Suite struct SmarterSongMatchTests {
    @Test func theSameLengthOnAnotherAlbumIsTheSameRecording() {
        #expect(Shelf.match("Low Tide", "The Quiet Fields", album: "Low Tide - Single", duration: 180.7) == .sure(Shelf.tide, .sameSong))
        #expect(Shelf.match("Low Tide", "The Quiet Fields", album: "Greatest Hits", duration: 181.9) == .sure(Shelf.tide, .sameSong))
        // Without a length, or a clearly different one, it is asked.
        #expect(Shelf.match("Low Tide", "The Quiet Fields", album: "Seaside") == .close(Shelf.tide, .otherAlbum("Best Of")))
        #expect(Shelf.match("Low Tide", "The Quiet Fields", album: "Seaside", duration: 186) == .close(Shelf.tide, .otherAlbum("Best Of")))
    }

    @Test func aFileAddedByHandNamesItsArtistInTheTitle() {
        #expect(Shelf.match("Juno Park - ANCHOR (Official Audio)", "", duration: 150) == .sure(Shelf.anchor, .sameSong))
        #expect(Shelf.match("juno park anchor (produced by someone)", "", duration: 150) == .sure(Shelf.anchor, .sameSong))
        #expect(Shelf.match("Juno Park - Anchor [HQ]", "", duration: 151) == .sure(Shelf.anchor, .sameSong))
    }

    @Test func aCopysExtraWordsMatchOnlyAtTheSameLength() {
        #expect(Shelf.match("Juno Park - Anchor SNIPPET (EXTENDED EDIT)", "", duration: 150) == .sure(Shelf.anchor, .sameSong))
        #expect(Shelf.match("Anchor snippet", "Juno Park", duration: 90) == .close(Shelf.anchor, .similarTitle))
        #expect(Shelf.match("Anchor snippet", "Juno Park") == .close(Shelf.anchor, .similarTitle))
    }

    @Test func anEditMarkAtTheSameLengthIsTheSameCut() {
        #expect(Shelf.match("Anchor (Extended Edit)", "Juno Park", album: "Rope", duration: 149) == .sure(Shelf.anchor, .sameSong))
        #expect(Shelf.match("Anchor (Radio Edit)", "Juno Park", duration: 120) == .close(Shelf.anchor, .otherVersion(.edit)))
    }

    @Test func liveRemixAndTheOthersStayAnotherVersionWhateverTheLength() {
        #expect(Shelf.match("Harbour", "The Quiet Fields", duration: 240) == .close(Shelf.harbourLive, .otherVersion(.live)))
        #expect(Shelf.match("Harbour (Acoustic)", "The Quiet Fields", duration: 240) == .close(Shelf.harbourLive, .otherVersion(.acoustic)))
        #expect(Shelf.match("Harbour Lights", "Juno Park", duration: 260) == .close(Shelf.lights, .otherVersion(.remix)))
    }

    @Test func creditsJoinedByBulletsFindTheArtist() {
        #expect(Shelf.match("Glass Rooms", "Mara Vell", album: "Glass", duration: 201) == .sure(Shelf.credits, .sameSong))
    }

    @Test func aTitleWithNoKnownArtistStaysAsBefore() {
        #expect(Shelf.match("Anchor", "") == .close(Shelf.anchor, .noArtistGiven))
        #expect(Shelf.match("Someone Else - Anchor", "") == .missing(.notOnServer))
        #expect(Shelf.match("Unheard Song", "", duration: 100) == .missing(.notOnServer))
    }
}
