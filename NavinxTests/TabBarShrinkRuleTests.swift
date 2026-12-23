import CoreGraphics
import QuartzCore
import Testing
@testable import Navinx

/// C83: beside the player on the Duo's inner display, the tab bar shrinks on a scroll down (`TabBarShrinkRule`);
/// C88: to 0.70, its glass's foot kept; C92 (D272): only the top of the page brings it back.
struct TabBarShrinkRuleTests {
    private func run(_ offsets: [CGFloat]) -> TabBarShrinkRule {
        var rule = TabBarShrinkRule()
        offsets.forEach { rule.scrolled(to: $0) }
        return rule
    }

    @Test func aScrollDownShrinksTheBar() {
        #expect(run([0, 20, 40, 60, 80]).isShrunk)
    }

    @Test func notNearTheTop() {
        // Down past the travel, but not past `start`.
        #expect(!run([0, 15, 30, 38]).isShrunk)
    }

    @Test func aScrollUpKeepsItSmall() {
        // C92: back up most of the way, still small; only the top restores it.
        #expect(run([0, 50, 100, 150, 140, 130, 80, 30, 10, 3]).isShrunk)
        #expect(!run([0, 50, 100, 150, 80, 30, 1]).isShrunk)
    }

    @Test func smallMovementsChangeNothing() {
        // Shrunk, then a few points up and down (a finger resting on the page).
        #expect(run([0, 50, 100, 150, 145, 150, 144, 149]).isShrunk)
        // Restored at the top, then a few points down.
        #expect(!run([0, 100, 200, 0, 5, 10]).isShrunk)
    }

    @Test func theTopRestoresIt() {
        #expect(!run([0, 100, 200, 300, 400, 2]).isShrunk)
        // A pull past the top too (negative offsets).
        #expect(!run([0, 100, 200, -10]).isShrunk)
    }

    @Test func downAgainAfterARestore() {
        #expect(run([0, 100, 200, 0, 30, 60, 90]).isShrunk)
    }

    @Test func resetForgetsThePage() {
        var rule = run([0, 100, 200])
        #expect(rule.isShrunk)
        rule.reset()
        #expect(!rule.isShrunk)
    }

    @Test @MainActor func theBarShrinksToSeventyPercent() {
        #expect(DuoSplitChrome.shrunkScale == 0.70)
    }

    @Test func theGlassFootStaysPut() {
        // A bar 64 pt tall whose glass ends 44 pt down (the rest is the home indicator's room): scaled about the
        // middle and moved down by `drop`, the point 44 pt down lands where it was.
        let height: CGFloat = 64, foot: CGFloat = 44, scale: CGFloat = 0.70
        let drop = TabBarShrinkRule.drop(scale: scale, height: height, foot: foot)
        let footAfter = height / 2 + (foot - height / 2) * scale + drop
        #expect(abs(footAfter - foot) < 0.001)
        // With the glass down to the bar's own foot, it's half of what the bar loses.
        #expect(abs(TabBarShrinkRule.drop(scale: scale, height: height, foot: height) - height * (1 - scale) / 2) < 0.001)
    }
}

/// D282: the page's offset as split view opens is where a scroll starts from, not a scroll.
struct TabBarShrinkBaseTests {
    /// The rule's answers to a run of offsets, in order.
    private func answers(_ rule: inout TabBarShrinkRule, _ offsets: [CGFloat]) -> [Bool] {
        offsets.map { rule.scrolled(to: $0) }
    }

    @Test func aPageAlreadyScrolledDoesNotShrinkTheBar() {
        var rule = TabBarShrinkRule()
        rule.rebase(to: 300)
        #expect(!rule.isShrunk)
        // Reflowing as the app narrows: still only where it stands.
        rule.rebase(to: 340)
        #expect(!rule.isShrunk)
        // A few points of scroll: nothing yet. Twelve down from there: small. Back up it stays small, until the top.
        #expect(answers(&rule, [346, 353, 200, 0]) == [false, true, true, false])
    }

    @Test func scrollingUpFromTheBaseKeepsItBig() {
        var rule = TabBarShrinkRule()
        rule.rebase(to: 300)
        // Up, a little down, then down by the travel from where it turned: small.
        #expect(answers(&rule, [250, 255, 263]) == [false, false, true])
    }
}

/// The train's own spring (`SplitTrain.spring`), which since C104 moves only the glass carried across a fold and
/// the cars' last bit of way into the rail (the cars themselves go by `SplitCloseGeometry.carProgress`): with no
/// bounce it never passes its end, comes to rest, and turned round mid-way carries on from where it is.
@MainActor
struct SplitTrainSpringTests {
    private func run(from start: CGFloat, to target: CGFloat, seconds: Double, velocity: CGFloat = 0) -> (x: CGFloat, v: CGFloat, peak: CGFloat) {
        var x = start, v = velocity, peak = start
        for _ in 0..<Int(seconds * 60) {
            SplitTrain.spring(&x, &v, to: target, dt: 1.0 / 60, duration: SplitTrain.unitDuration, bounce: 0)
            peak = max(peak, x)
        }
        return (x, v, peak)
    }

    @Test func theGlassNeverPassesItsEndAndSettles() {
        let glass = run(from: 0, to: 1, seconds: 1.5)
        #expect(glass.peak <= 1.0005)
        #expect(abs(glass.x - 1) < 0.002 && abs(glass.v) < 0.02)
    }

    @Test func turnedRoundItKeepsItsPlace() {
        // Halfway to the half, then sent back: the next step starts from where it was, no jump.
        var glass = run(from: 0, to: 1, seconds: 0.15)
        let before = glass.x
        SplitTrain.spring(&glass.x, &glass.v, to: 0, dt: 1.0 / 60, duration: SplitTrain.unitDuration, bounce: 0)
        #expect(abs(glass.x - before) < 0.1)
        let back = run(from: glass.x, to: 0, seconds: 1.5, velocity: glass.v)
        #expect(abs(back.x) < 0.002)
    }

    @Test func theShrinkKeepsTheFootInAnyHolder() {
        // N105: drawn by the bar's holder, wherever the bar stands in it (0.70 about the bar's middle, its foot kept).
        let holder = CGRect(x: 0, y: 0, width: 476, height: 669)
        let middle = CGPoint(x: 238, y: 627.5) // a bar 83 pt tall at the holder's foot
        let t = TabBarShrinkRule.transform(scale: 0.7, bar: CGSize(width: 476, height: 83), foot: 58, middle: middle, holder: holder)
        func drawn(_ p: CGPoint) -> CGPoint {
            CGPoint(x: (p.x - holder.midX) * t.m11 + holder.midX + t.m41, y: (p.y - holder.midY) * t.m22 + holder.midY + t.m42)
        }
        let foot = drawn(CGPoint(x: 238, y: 586 + 58))
        #expect(abs(foot.y - 644) < 0.001 && abs(foot.x - 238) < 0.001)
        #expect(abs(drawn(CGPoint(x: 338, y: 600)).x - 308) < 0.001)
    }

    @Test func standingTiesAreKept() {
        #expect(!SplitTrain.isTie(CABasicAnimation(keyPath: "position")))
        #expect(!SplitTrain.isTie(CASpringAnimation(keyPath: "bounds")))
    }
}
