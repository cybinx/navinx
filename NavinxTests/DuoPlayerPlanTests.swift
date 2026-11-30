import CoreGraphics
import SwiftUI
import Testing
@testable import Navinx

/// C84: now playing on the iPhone Duo, the rail in the side strip and the inner display's full screen
/// (`DuoPlayerPlan`).
@MainActor
struct DuoPlayerPlanTests {
    private let rows: [DuoPlayerPiece: CGFloat] = [.title: 56, .progress: 44, .transport: 76, .volume: 30]
    private let rail = CGSize(width: 44, height: 268)

    /// The cover display upright: 466 x 678 with the 84 pt strip on the trailing edge.
    private var cover: DuoPlayerShape {
        DuoPlayerShape(size: CGSize(width: 466, height: 678), arrangement: .column, railSide: .trailing, railWidth: 84, bottomInset: 20)
    }

    /// The inner display over the whole window (951 x 669), alone or with a panel.
    private func full(_ arrangement: DuoPlayerArrangement) -> DuoPlayerShape {
        DuoPlayerShape(
            size: CGSize(width: 951, height: 669), arrangement: arrangement, railSide: .trailing, railWidth: 84,
            barWidth: DuoPlayerPlan.barWidth, hinge: DuoSplit.hinge(in: CGSize(width: 951, height: 669)), bottomInset: 20
        )
    }

    @Test func onlyAOneSidedStripIsTheDuos() {
        #expect(DuoPlayerPlan.strip(leading: 0, trailing: 84)?.side == .trailing)
        #expect(DuoPlayerPlan.strip(leading: 84, trailing: 0)?.side == .leading)
        // A phone turned has its insets on both sides; upright, none.
        #expect(DuoPlayerPlan.strip(leading: 62, trailing: 62) == nil)
        #expect(DuoPlayerPlan.strip(leading: 0, trailing: 0) == nil)
    }

    @Test func theRailStandsInTheStripUnderTheSystemsCircle() {
        let frames = DuoPlayerPlan.frames(cover, heights: rows, rail: rail)
        let rail = try! #require(frames[.rail])
        #expect(rail.minX >= 466 - 84 && rail.maxX <= 466)
        #expect(rail.minY >= DuoPlayerPlan.railTop)
        #expect(rail.maxY <= 678)
        // Nothing of the column reaches into the strip.
        for piece in [DuoPlayerPiece.art, .title, .progress, .transport, .volume] {
            #expect(frames[piece]!.maxX <= 466 - 84, "\(piece)")
        }
    }

    @Test func theColumnStacksDownToTheFoot() {
        let frames = DuoPlayerPlan.frames(cover, heights: rows, rail: rail)
        let order: [DuoPlayerPiece] = [.art, .title, .progress, .transport, .volume]
        for (upper, lower) in zip(order, order.dropFirst()) {
            #expect(frames[upper]!.maxY <= frames[lower]!.minY, "\(upper) over \(lower)")
        }
        #expect(frames[.art]!.minY >= DuoPlayerPlan.topBand(cover))
        #expect(frames[.volume]!.maxY <= 678)
        #expect(frames[.art]!.width == frames[.art]!.height)
    }

    @Test func aShortTurnedPageKeepsTheRailOnTheFoot() {
        let shape = DuoPlayerShape(size: CGSize(width: 678, height: 445), arrangement: .wide, railSide: .leading, railWidth: 84)
        let rail = DuoPlayerPlan.frames(shape, heights: rows, rail: rail)[.rail]!
        #expect(rail.minX >= 0 && rail.maxX <= 84)
        #expect(rail.maxY <= 445)
    }

    @Test func fullScreenPutsTheCoverLeftOfTheHingeAndTheRestRightOfIt() {
        let shape = full(.wide)
        let frames = DuoPlayerPlan.frames(shape, heights: rows, rail: rail)
        let hinge = shape.hinge!
        #expect(frames[.art]!.minX >= DuoPlayerPlan.barWidth)
        #expect(frames[.art]!.maxX <= hinge)
        for piece in [DuoPlayerPiece.title, .progress, .transport, .volume] {
            #expect(frames[piece]!.minX >= hinge, "\(piece)")
            #expect(frames[piece]!.maxX <= 951 - 84, "\(piece)")
        }
        // Bigger than in the half beside the app.
        let half = DuoPlayerShape(
            size: CGSize(width: 475, height: 669), arrangement: .column, railSide: .trailing, railWidth: 84,
            barWidth: DuoPlayerPlan.barWidth, bottomInset: 20
        )
        #expect(frames[.art]!.width > DuoPlayerPlan.frames(half, heights: rows, rail: rail)[.art]!.width)
    }

    @Test func theAsideTakesTheRightOfTheHingeAndTheColumnTheLeft() {
        let shape = full(.columnBesideAside)
        let frames = DuoPlayerPlan.frames(shape, heights: rows, rail: rail)
        let hinge = shape.hinge!
        #expect(frames[.aside]!.minX == hinge)
        #expect(abs(frames[.aside]!.maxX - 867) < 0.5)
        for piece in [DuoPlayerPiece.art, .title, .progress, .transport, .volume] {
            #expect(frames[piece]!.maxX <= hinge, "\(piece)")
            #expect(frames[piece]!.minX >= DuoPlayerPlan.barWidth, "\(piece)")
        }
    }

    @Test func aBlendsWeightsAddUpAndEndOnOneArrangement() {
        for (wide, beside) in [(0.0, 0.0), (0.3, 0.0), (1.0, 0.6), (0.5, 0.5), (1.0, 1.0)] {
            let weights = DuoPlayerPlan.weights(wide: wide, beside: beside)
            #expect(abs(weights.reduce(0) { $0 + $1.1 } - 1) < 0.0001)
        }
        #expect(DuoPlayerPlan.weights(wide: 0, beside: 0).first { $0.1 == 1 }?.0 == .column)
        #expect(DuoPlayerPlan.weights(wide: 1, beside: 0).first { $0.1 == 1 }?.0 == .wide)
        #expect(DuoPlayerPlan.weights(wide: 1, beside: 1).first { $0.1 == 1 }?.0 == .columnBesideAside)
    }

    @Test func whileItWidensEachArrangementKeepsItsOwnWidth() {
        // Halfway across: the column is laid out as in the half, the rest as over the whole display.
        var shape = full(.wide)
        shape.size.width = 700
        shape.hinge = nil
        shape.displayWidth = 951
        #expect(shape.arranged(.column).size.width == 951 - DuoSplit.hinge(in: CGSize(width: 951, height: 669)))
        #expect(shape.arranged(.column).hinge == nil)
        #expect(shape.arranged(.wide).size.width == 951)
        #expect(shape.arranged(.columnBesideAside).hinge == DuoSplit.hinge(in: CGSize(width: 951, height: 669)))
    }

    @Test func fullScreenStartsAloneAndItsAsidesSwap() {
        let model = DuoFullScreen()
        model.toggle(.queue)
        #expect(model.aside == nil, "no aside outside full screen")
        model.set(true)
        model.toggle(.queue)
        #expect(model.aside == .queue)
        model.toggle(.lyrics)
        #expect(model.aside == .lyrics)
        model.toggle(.lyrics)
        #expect(model.aside == nil)
        model.toggle(.queue)
        model.set(false)
        model.set(true)
        #expect(model.aside == nil, "full screen starts with the player alone")
    }

    /// C89: the panel slides in from the page's trailing edge rather than growing, is parked far off when out, and
    /// the lyrics and the queue sit side by side inside it.
    @Test func theAsideSlidesFromThePagesEdgeAndItsPagesSideBySide() {
        let open = CGRect(x: 476, y: 0, width: 411, height: 669)
        #expect(DuoAsideSlide.frame(open: open, asideIn: 1, pageWidth: 951) == open)
        let half = DuoAsideSlide.frame(open: open, asideIn: 0.5, pageWidth: 951)
        #expect(half.size == open.size, "it slides; it doesn't grow")
        #expect(abs(half.minX - (476 + 951) / 2) < 0.001)
        #expect(DuoAsideSlide.frame(open: open, asideIn: 0, pageWidth: 951).minX > 951 + 1000, "out of the way when out")
        let lyrics = DuoAsideSlide.offsets(showsQueue: false, width: 411)
        #expect(lyrics.lyrics == 0 && lyrics.queue == -411, "the queue waits left of the lyrics")
        let queue = DuoAsideSlide.offsets(showsQueue: true, width: 411)
        #expect(queue.lyrics == 411 && queue.queue == 0, "the lyrics have left to the right")
    }

    @Test func theCoversSwipeNeverStartsByTheFullScreenBar() {
        let bar = CGRect(x: 520, y: 200, width: DuoFullScreenBar.touchWidth, height: DuoFullScreenBar.touchHeight)
        #expect(DuoBarZone.covers(CGPoint(x: 540, y: 400), bar: bar), "on the bar")
        #expect(DuoBarZone.covers(CGPoint(x: 520 + 48 + 15, y: 400), bar: bar), "just off it, toward the cover")
        #expect(!DuoBarZone.covers(CGPoint(x: 520 + 48 + 40, y: 400), bar: bar), "well on the cover")
        #expect(!DuoBarZone.covers(CGPoint(x: 540, y: 400), bar: nil), "no bar on the display")
    }
}
