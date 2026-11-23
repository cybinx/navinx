import SwiftUI
import Testing
@testable import Navinx

/// Now playing holds the safe area it had at rest while the host moves it (C74).
@Suite struct NowPlayingRestInsetsTests {
    private let rest = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
    /// What the page itself reports once pulled down: the top gone, the bottom shrinking with the drag.
    private let pulled = EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)

    @Test func movedOnlyWhileDrawnDragged() {
        #expect(!NowPlayingRestInsets.isMoved(drag: 0))
        #expect(NowPlayingRestInsets.isMoved(drag: 0.3))
        #expect(NowPlayingRestInsets.isMoved(drag: 120))
    }

    @Test func atRestThePagesOwnInsetsAreUsed() {
        let pinned = NowPlayingRestInsets.pinned(rest: rest, isMoved: false)
        #expect(pinned == nil)
        let live = EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        #expect(NowPlayingRestInsets.layout(live: live, pinned: pinned) == live)
        #expect(NowPlayingRestInsets.ignoredEdges(.all, pinned: pinned) == .all)
        #expect(NowPlayingRestInsets.reach(.all, pinned: pinned) == EdgeInsets())
    }

    @Test func movedTheRestInsetsAreHeld() {
        let pinned = NowPlayingRestInsets.pinned(rest: rest, isMoved: true)
        #expect(pinned == rest)
        #expect(NowPlayingRestInsets.layout(live: pulled, pinned: pinned) == rest)
        // What covers the safe area reaches the screen's edges by the rest insets, not by its own.
        #expect(NowPlayingRestInsets.ignoredEdges(.all, pinned: pinned) == [])
        #expect(NowPlayingRestInsets.reach(.all, pinned: pinned) == rest)
    }

    @Test func movedBeforeAnyRestUsesItsOwn() {
        let pinned = NowPlayingRestInsets.pinned(rest: nil, isMoved: true)
        #expect(pinned == nil)
        #expect(NowPlayingRestInsets.layout(live: pulled, pinned: pinned) == pulled)
        #expect(NowPlayingRestInsets.ignoredEdges(.horizontal, pinned: pinned) == .horizontal)
    }

    @Test func reachKeepsToTheEdgesAskedFor() {
        let sides = EdgeInsets(top: 24, leading: 12, bottom: 20, trailing: 8)
        #expect(NowPlayingRestInsets.reach(.horizontal, pinned: sides) == EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8))
        #expect(NowPlayingRestInsets.reach(.top, pinned: sides) == EdgeInsets(top: 24, leading: 0, bottom: 0, trailing: 0))
    }
}
