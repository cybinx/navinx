import Foundation
import Testing
@testable import PlaybackKit

/// C105 (D284): when the next song is fetched.
@Suite struct NextLineUpTests {
    @Test func theNextSongWaitsForTheCurrentOneToBeFetched() {
        #expect(NextLineUp.isDue(currentIsFile: true, isFetched: false, position: 0, duration: 200))
        #expect(NextLineUp.isDue(currentIsFile: false, isFetched: true, position: 0, duration: 200))
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 10, duration: 200))
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: nil, duration: nil))
        // Close to the end it's lined up anyway, so the change stays gapless.
        #expect(NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 171, duration: 200))
    }

    /// N95: a crossfade's overlap earlier, so the own engine's feed (up to 30 s ahead) has it by the overlap's start.
    @Test func aCrossfadeLinesItUpItsOverlapEarlier() {
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 155, duration: 200))
        #expect(NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 159, duration: 200, overlap: 12))
        #expect(!NextLineUp.isDue(currentIsFile: false, isFetched: false, position: 157, duration: 200, overlap: 12))
    }
}
