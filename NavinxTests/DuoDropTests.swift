@testable import AppCore
import CoreGraphics
import Testing
@testable import Navinx

/// The water drop's path on the Duo's rail (C30 bug 19): the mini-player's fold into the circle.
struct DuoDropTests {
    private let capsule = CGRect(x: 16, y: 597, width: 350, height: 48)
    private let circle = CGRect(x: 401, y: 338, width: 44, height: 44)

    @Test func itStartsAsTheCapsuleAndLandsAsTheCircle() {
        #expect(DuoDrop.frame(at: 0, capsule: capsule, circle: circle) == capsule)
        let landed = DuoDrop.frame(at: DuoDrop.landing, capsule: capsule, circle: circle)
        #expect(abs(landed.minX - circle.minX) < 0.01 && abs(landed.minY - circle.minY) < 0.01)
        #expect(abs(landed.width - 44) < 0.01 && abs(landed.height - 44) < 0.01)
        let end = DuoDrop.frame(at: 1, capsule: capsule, circle: circle)
        #expect(abs(end.width - 44) < 0.01 && abs(end.height - 44) < 0.01)
        #expect(abs(end.midY - circle.midY) < 0.01)
    }

    @Test func itRunsRightAlongTheFootThenRisesUpTheStrip() {
        let turn = DuoDrop.frame(at: DuoDrop.turn, capsule: capsule, circle: circle)
        // At the turn: under the circle, still at the capsule's height, wider than tall.
        #expect(abs(turn.midX - circle.midX) < 0.01)
        #expect(turn.midY == capsule.midY)
        #expect(turn.width > turn.height)
        var lastX = capsule.midX
        for step in 1...10 {
            let frame = DuoDrop.frame(at: DuoDrop.turn * CGFloat(step) / 10, capsule: capsule, circle: circle)
            #expect(frame.midY == capsule.midY)
            #expect(frame.midX >= lastX)
            lastX = frame.midX
        }
        var lastY = capsule.midY
        for step in 1...10 {
            let t = DuoDrop.turn + (DuoDrop.landing - DuoDrop.turn) * CGFloat(step) / 10
            let frame = DuoDrop.frame(at: t, capsule: capsule, circle: circle)
            #expect(abs(frame.midX - circle.midX) < 0.01)
            #expect(frame.midY <= lastY)
            lastY = frame.midY
        }
        // Mid-rise it's taller than wide.
        let rising = DuoDrop.frame(at: (DuoDrop.turn + DuoDrop.landing) / 2, capsule: capsule, circle: circle)
        #expect(rising.height > rising.width)
    }

    @Test func itJiggles() {
        let sizes = stride(from: DuoDrop.landing, through: 1, by: 0.01).map {
            DuoDrop.frame(at: $0, capsule: capsule, circle: circle).height
        }
        #expect(sizes.contains { $0 > 46 })
        #expect(sizes.contains { $0 < 42.5 })
        #expect(sizes.allSatisfy { abs($0 - 44) < 44 * DuoDrop.jiggle })
    }

    @Test func theCapsulesLookGoesEarlyAndTheCoverIsInTheDropByTheTurn() {
        #expect(DuoDrop.capsuleOpacity(at: 0) == 1)
        #expect(DuoDrop.capsuleOpacity(at: DuoDrop.turn) == 0)
        #expect(DuoDrop.artProgress(at: 0) == 0)
        #expect(DuoDrop.artProgress(at: DuoDrop.turn) == 1)
    }

    @Test func aReversalStartsWhereTheDropIs() {
        // C87: an unfold from the circle at rest starts at the landing (the same round circle); a fold turned
        // round mid-way starts where it is.
        #expect(DuoDrop.unfoldStart(from: 1) == DuoDrop.landing)
        #expect(DuoDrop.unfoldStart(from: 0.4) == 0.4)
        let atRest = DuoDrop.frame(at: 1, capsule: capsule, circle: circle)
        let landed = DuoDrop.frame(at: DuoDrop.landing, capsule: capsule, circle: circle)
        #expect(abs(atRest.midY - landed.midY) < 0.01 && abs(atRest.width - landed.width) < 0.01)
        #expect(abs(DuoDrop.unfoldSpeed * DuoDrop.unfoldDuration - DuoDrop.landing) < 0.001)
    }

    @Test func theParkedCircleGoesDownOnlyInTheStrip() {
        #expect(DuoPark.offset(progress: 0, at: 1, travel: 54) == 0)
        #expect(DuoPark.offset(progress: 1, at: 1, travel: 54) == 54)
        #expect(DuoPark.offset(progress: 1, at: DuoDrop.turn, travel: 54) == 0, "not along the page's foot")
    }

    @Test func theTimingsAddUp() {
        // C82: faster, 0.7 s from 0.9, the unfold 0.4 s.
        #expect(abs(DuoDrop.foldDuration - 0.7) < 0.001)
        #expect(abs(DuoDrop.unfoldDuration - 0.4) < 0.001)
        #expect(DuoDrop.turn < DuoDrop.landing && DuoDrop.landing < 1)
    }
}

/// The circle's buttons (C82): where their row stands and how it grows out of the circle, and when it shows.
@MainActor struct DuoCircleControlsTests {
    private let circle = CGRect(x: 401, y: 338, width: 44, height: 44)
    private let window = CGSize(width: 466, height: 678)

    @Test func theRowGrowsLeftOutOfTheCircleAtItsHeight() {
        // C87: one glass the circle's height, its trailing edge the circle's; the art, then three 36 pt buttons.
        let row = DuoCircleControlsLayout.row(circle: circle, window: window)
        #expect(row.maxX == circle.maxX && row.minY == circle.minY && row.height == circle.height)
        #expect(row.width == DuoCircleControlsLayout.width)
        #expect(DuoCircleControlsLayout.buttonSize < 44, "smaller than the old 44 pt buttons")
        #expect(DuoCircleControlsLayout.button(2, row: row).maxX <= row.maxX)
        #expect(DuoCircleControlsLayout.button(0, row: row).minX >= row.minX + DuoCircleControlsLayout.inset + DuoCircleControlsLayout.artSize)
        // A circle too near the leading edge keeps the row inside the window.
        let near = DuoCircleControlsLayout.row(circle: CGRect(x: 60, y: 300, width: 44, height: 44), window: window)
        #expect(near.minX == DuoCircleControlsLayout.margin)
    }

    @Test func theButtonsShowAsTheArtPassesThem() {
        let row = DuoCircleControlsLayout.row(circle: circle, window: window)
        for index in 0..<3 {
            #expect(DuoCircleControlsLayout.reveal(index, at: 0, circle: circle, row: row) == 0)
            #expect(DuoCircleControlsLayout.reveal(index, at: 1, circle: circle, row: row) == 1)
        }
        // Halfway, Next (nearest the circle) shows before Previous (which the art is still passing).
        let next = DuoCircleControlsLayout.reveal(2, at: 0.5, circle: circle, row: row)
        let previous = DuoCircleControlsLayout.reveal(0, at: 0.5, circle: circle, row: row)
        #expect(next > previous)
    }

    @Test func itGrowsOutOfTheCircle() {
        let row = DuoCircleControlsLayout.row(circle: circle, window: window)
        #expect(DuoCircleControlsLayout.frame(at: 0, circle: circle, row: row) == circle)
        #expect(DuoCircleControlsLayout.frame(at: 1, circle: circle, row: row) == row)
        let half = DuoCircleControlsLayout.frame(at: 0.5, circle: circle, row: row)
        #expect(half.minX < circle.minX && half.minX > row.minX)
        #expect(half.width > circle.width && half.width < row.width)
    }

    @Test func theyShowOnlyOnTheFoldedCircleAndCloseWhenThePageMoves() async {
        let clock = GateTestClock()
        let chrome = DuoChrome(gate: ChromeGate(after: clock.schedule))
        chrome.showControls()
        #expect(!chrome.showsControls, "not before the fold")
        chrome.fold()
        // The fold's steps (with no accessory here it cross-fades) and the gate's settle.
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(1000))
        clock.advance(by: .seconds(2))
        #expect(chrome.stage == .folded)
        chrome.showControls()
        #expect(chrome.showsControls)
        chrome.scrolled(to: 200)
        #expect(!chrome.showsControls, "the page moving closes them")
        chrome.showControls()
        chrome.unfold()
        #expect(!chrome.showsControls, "the unfold closes them")
    }

    @Test func aSwipeTowardTheCircleClosesThem() {
        // C92: to the right (toward the circle), far enough and mostly sideways.
        #expect(DuoCircleControlsLayout.isSwipeBack(CGSize(width: 30, height: 6)))
        #expect(!DuoCircleControlsLayout.isSwipeBack(CGSize(width: 12, height: 0)), "too short")
        #expect(!DuoCircleControlsLayout.isSwipeBack(CGSize(width: -40, height: 0)), "the other way")
        #expect(!DuoCircleControlsLayout.isSwipeBack(CGSize(width: 30, height: 40)), "mostly up or down")
    }

    @Test func theHeldCircleCoversNothingElse() {
        // C92: held open, the circle and its row are 5 % bigger about the circle's middle. On the cover display
        // (466 x 678, the 84 pt strip): the rail's glass 2 pt above its top tab, 12 pt under the circle; the strip's
        // toolbar buttons end well above (the folded Search is the lowest, about 150 pt over the circle on the
        // album page: anything 3 pt or more above the circle at rest stays clear).
        let scale = DuoCircleControlsLayout.heldScale
        #expect(scale == 1.05)
        let centre = CGPoint(x: circle.midX, y: circle.midY)
        let row = DuoCircleControlsLayout.row(circle: circle, window: window)
        let grownRow = DuoCircleControlsLayout.grown(row, scale: scale, about: centre)
        let grownCircle = DuoCircleControlsLayout.grown(circle, scale: scale, about: centre)
        let railGlass = CGRect(x: window.width - 84 + 10, y: circle.maxY + DuoFoldedPlayerBar.railGap - 2, width: 64, height: 200)
        let toolbar = CGRect(x: window.width - 84 + 18, y: 60, width: 48, height: circle.minY - 3 - 60)
        for grown in [grownRow, grownCircle] {
            #expect(!grown.intersects(railGlass), "clear of the rail")
            #expect(railGlass.minY - grown.maxY >= RailClearance.clearance, "at least the clearance above the rail")
            #expect(!grown.intersects(toolbar), "clear of the strip's buttons above")
            #expect(grown.maxX <= window.width && grown.minX >= 0, "inside the window")
        }
        // At rest the grown circle needs no shift; a held tab's lens 10 pt up shifts it (never shrinks it).
        #expect(RailClearance.lift(circle: circle, scale: scale, reach: railGlass.minY) == 0)
        let lift = RailClearance.lift(circle: circle, scale: scale, reach: railGlass.minY - 10)
        #expect(abs(grownCircle.maxY - lift + RailClearance.clearance - (railGlass.minY - 10)) < 0.001)
    }

    @Test func theCircleRisesClearOfAHeldTab() {
        // C92: the circle 12 pt above the rail's top tab, its glass 2 pt above that: at rest, no lift.
        let railTop = circle.maxY + DuoFoldedPlayerBar.railGap
        #expect(RailClearance.lift(circle: circle, reach: nil) == 0)
        #expect(RailClearance.lift(circle: circle, reach: railTop - 2) == 0, "the rail's glass at rest")
        // The held tab's lens grows 10 pt above the button: the circle rises to stay 8 pt clear of it.
        let lift = RailClearance.lift(circle: circle, reach: railTop - 10)
        #expect(lift > 0)
        #expect(abs(circle.maxY - lift + RailClearance.clearance - (railTop - 10)) < 0.001)
    }
}

/// The strip's buttons folding into Search with the circle (C86, D267): only upright on the cover display, set
/// as the fold starts and cleared as the unfold starts.
@MainActor struct StripFoldTests {
    @Test func theStripFoldsWithTheCircleOnlyUpright() async {
        #expect(StripFoldRule.folds(chromeFolds: true, hasRail: true, isLandscape: false))
        #expect(!StripFoldRule.folds(chromeFolds: true, hasRail: false, isLandscape: false), "the phone and the inner display")
        #expect(!StripFoldRule.folds(chromeFolds: true, hasRail: true, isLandscape: true), "landscape has room")
        #expect(!StripFoldRule.folds(chromeFolds: false, hasRail: true, isLandscape: false))

        let clock = GateTestClock()
        let chrome = DuoChrome(gate: ChromeGate(after: clock.schedule))
        func settle() async {
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(1000))
            clock.advance(by: .seconds(2))
        }
        chrome.fold()
        await settle()
        #expect(chrome.foldsStrip && chrome.stripIsFolded(hasRail: true, isLandscape: false))
        chrome.unfold()
        await settle()
        #expect(!chrome.foldsStrip, "the top of the page spreads the buttons out again")
        // Turned, the circle's fold leaves the strip alone.
        chrome.isUpright = false
        chrome.fold()
        await settle()
        #expect(chrome.stage == .folded && !chrome.foldsStrip)
        chrome.reset()
        #expect(!chrome.foldsStrip)
    }

    /// C87: only a page with a folding group has buttons moved, and holding its folded Search parks the circle;
    /// the page moving brings it back and folds the group again.
    @Test func holdingSearchParksTheCircleUntilThePageMoves() async {
        let clock = GateTestClock()
        let chrome = DuoChrome(gate: ChromeGate(after: clock.schedule))
        func settle() async {
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(1000))
            clock.advance(by: .seconds(2))
        }
        chrome.scrolled(to: 200)
        await settle()
        #expect(chrome.stage == .folded && chrome.foldsStrip)
        #expect(!chrome.holdsSearch, "no page with a group: Home's buttons never move")
        chrome.holdSearch()
        #expect(!chrome.circleParked)
        chrome.stripGroupAppeared()
        #expect(chrome.holdsSearch)
        chrome.holdSearch()
        #expect(chrome.circleParked && !chrome.foldsStrip && chrome.isFolded, "parked, the group spread, still folded")
        chrome.scrolled(to: 205)
        #expect(chrome.circleParked, "a small move keeps it")
        chrome.scrolled(to: 230)
        #expect(!chrome.circleParked && chrome.foldsStrip, "the page moving brings it back")
        chrome.stripGroupWent()
        #expect(!chrome.hasStripGroup)
    }

    /// C87: after a posture flip (the rail gone and back, each a reset) the circle comes back from where the
    /// page is; without the rail nothing folds.
    @Test func theCircleComesBackAfterAFlip() async {
        let clock = GateTestClock()
        let chrome = DuoChrome(gate: ChromeGate(after: clock.schedule))
        func settle() async {
            for _ in 0..<5 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(1000))
            clock.advance(by: .seconds(2))
        }
        chrome.scrolled(to: 300)
        await settle()
        #expect(chrome.isFolded)
        chrome.hasRail = false
        chrome.reset()
        chrome.fold()
        #expect(!chrome.isFolded, "no fold without the rail")
        chrome.pageMoved(to: 320, hasRail: false)
        chrome.hasRail = true
        chrome.reset()
        chrome.railReturned()
        await settle()
        #expect(chrome.isFolded && chrome.stage == .folded, "the page is still scrolled: folded again")
    }
}

/// C104 (D280 (8), (9)): where the circle goes when something stands over its place.
struct DuoCirclePlaceTests {
    /// The cover display upright: the circle 12 pt above the rail's top tab (at 444 pt).
    private let rest = CGRect(x: 396, y: 388, width: 44, height: 44)
    private let cover = CGSize(width: 466, height: 678)

    @Test func nothingOverItItStaysAtRest() {
        let ceiling = DuoCirclePlace.ceiling(stripFoot: 217, window: cover)
        #expect(DuoCirclePlace.resolve(rest: rest, keyboardTop: nil, ceiling: ceiling) == .at(rest))
        // A keyboard that ends below it leaves it alone.
        #expect(DuoCirclePlace.resolve(rest: rest, keyboardTop: 460, ceiling: ceiling) == .at(rest))
    }

    @Test func itRisesClearOfTheKeyboard() {
        // The keyboard's top at 388 pt (290 pt tall): the circle 12 pt above it, under Back (to 217 pt) and one more button.
        let place = DuoCirclePlace.resolve(rest: rest, keyboardTop: 388, ceiling: 269)
        #expect(place == .at(CGRect(x: 396, y: 332, width: 44, height: 44)))
    }

    @Test func withAShortGapItMovesDownIntoTheMiddle() {
        // C107: the artist page's three strip buttons end at 333 pt, the rail's glass starts at 393 pt (five tabs):
        // the circle at rest would reach above 341, so it stands in the middle of the 60 pt gap, 8 pt each side.
        let fiveTabs = CGRect(x: 396, y: 339, width: 44, height: 44)
        #expect(DuoCirclePlace.resolve(rest: fiveTabs, keyboardTop: nil, ceiling: 333, railGlassTop: 393)
            == .at(CGRect(x: 396, y: 341, width: 44, height: 44)))
    }

    @Test func withNoRoomEvenSqueezedItGoesAway() {
        // A taller keyboard and three buttons in the strip (to 321 pt): 39 pt between them, no room.
        #expect(DuoCirclePlace.resolve(rest: rest, keyboardTop: 360, ceiling: 321) == .away)
        // The strip's own buttons reach its place at rest (five of them, to 425 pt): never over an app control.
        #expect(DuoCirclePlace.resolve(rest: rest, keyboardTop: nil, ceiling: 425, railGlassTop: 442) == .away)
        // With none, the system's clock at the strip's top is the limit.
        #expect(DuoCirclePlace.ceiling(stripFoot: nil, window: cover) == DuoCirclePlace.systemFoot)
        // A short strip (the cover display turned) has no circle of its own: no limit there.
        #expect(DuoCirclePlace.ceiling(stripFoot: 120, window: CGSize(width: 678, height: 466)) == 0)
    }

    @Test func aRailReadOutsideTheStripIsNotTaken() {
        // The cover display's rail read in the inner display's window: in the middle of a page.
        #expect(!DuoCirclePlace.isValid(railTop: CGRect(x: 396, y: 444, width: 44, height: 58), window: CGSize(width: 951, height: 669), strip: 84))
        #expect(DuoCirclePlace.isValid(railTop: CGRect(x: 396, y: 444, width: 44, height: 58), window: cover, strip: 84))
        // Below the window's foot (the inner display's portrait pass in the background), or with no strip.
        #expect(!DuoCirclePlace.isValid(railTop: CGRect(x: 396, y: 700, width: 44, height: 58), window: cover, strip: 84))
        #expect(!DuoCirclePlace.isValid(railTop: CGRect(x: 396, y: 444, width: 44, height: 58), window: cover, strip: 0))
    }
}
