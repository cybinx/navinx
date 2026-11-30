import CoreGraphics
import Testing
import UIKit
@testable import Navinx

/// C90: closing the Duo's split view is the open played backwards; the toolbar's buttons, the title and the circle
/// are where `SplitCloseGeometry` puts them along the split's value.
struct SplitCloseGeometryTests {
    @Test func buttonsRideFromTheNavigationBarToTheStrip() {
        let laid = CGPoint(x: 400, y: 36)
        let strip = CGPoint(x: 903, y: 180)
        // Beside the player: where UIKit lays them out.
        #expect(SplitCloseGeometry.towardStrip(laidOut: laid, strip: strip, master: 1) == CGVector(dx: 0, dy: 0))
        // Half way, half the way; at the whole width, in the strip (where the strip's own take over).
        #expect(SplitCloseGeometry.towardStrip(laidOut: laid, strip: strip, master: 0.5) == CGVector(dx: 251.5, dy: 72))
        #expect(SplitCloseGeometry.towardStrip(laidOut: laid, strip: strip, master: 0) == CGVector(dx: 503, dy: 144))
        // Out of range values are held at the ends.
        #expect(SplitCloseGeometry.towardStrip(laidOut: laid, strip: strip, master: -0.2) == CGVector(dx: 503, dy: 144))
    }

    /// C99: the title's text arrives at the whole width's frame exactly, its width included (the two fonts' words
    /// differ in shape, so a scale by the heights left it 8 pt narrow, growing to the right at the hand-over).
    @Test func theTitlesTextLandsOnItsWholeWidthFrame() {
        // Logged on the stand-in: beside the player, at the whole width.
        let beside = CGRect(x: 16, y: 27.7, width: 108.7, height: 40.7)
        let strip = CGRect(x: 20, y: 31, width: 90, height: 34)
        let atRest = SplitCloseGeometry.titleFrame(beside: beside, strip: strip, master: 1)
        #expect(abs(atRest.minX - beside.minX) < 0.001 && abs(atRest.minY - beside.minY) < 0.001 && abs(atRest.width - beside.width) < 0.001)
        let home = SplitCloseGeometry.titleFrame(beside: beside, strip: strip, master: 0)
        #expect(home.minX == strip.minX && home.width == strip.width && abs(home.midY - strip.midY) < 0.001)
        // Half way: the leading edge, the middle and the width half way, the text's shape kept.
        let half = SplitCloseGeometry.titleFrame(beside: beside, strip: strip, master: 0.5)
        #expect(abs(half.minX - 18) < 0.001 && abs(half.width - 99.35) < 0.001 && abs(half.height / half.width - beside.height / beside.width) < 0.0001)
        // The transform about the control's centre draws the laid out label there (the leading edge, the middle and
        // the trailing edge), wherever UIKit has laid it out (here, the half's size at the whole width's margin).
        let laidOut = CGRect(x: 20, y: 27.7, width: 108.7, height: 40.7)
        let centre = CGPoint(x: 80, y: 50)
        let t = SplitCloseGeometry.titleTransform(label: laidOut, controlCentre: centre, to: home)
        func drawn(_ p: CGPoint) -> CGPoint {
            CGPoint(x: centre.x + t.a * (p.x - centre.x) + t.tx, y: centre.y + t.d * (p.y - centre.y) + t.ty)
        }
        let leading = drawn(CGPoint(x: laidOut.minX, y: laidOut.midY))
        let trailing = drawn(CGPoint(x: laidOut.maxX, y: laidOut.midY))
        #expect(abs(leading.x - strip.minX) < 0.001 && abs(leading.y - strip.midY) < 0.001)
        #expect(abs(trailing.x - strip.maxX) < 0.001)
        // UIKit's layout reached the whole width's frame (to half a point).
        #expect(SplitCloseGeometry.titleArrived(laidOut: strip.offsetBy(dx: 0.3, dy: -0.2), strip: strip))
        #expect(!SplitCloseGeometry.titleArrived(laidOut: laidOut, strip: strip))
    }

    /// C98: the toolbar's glass goes with its buttons, its shape too: the strip's tall capsule round History and
    /// the gear one under the other, the bar's wide one round them side by side.
    @Test func theToolbarsGlassChangesShapeOnItsWay() {
        let laid = CGRect(x: 218, y: 24, width: 105, height: 48)
        let strip = CGRect(x: 606, y: 24, width: 48, height: 100)
        #expect(SplitCloseGeometry.frame(laidOut: laid, strip: strip, master: 1) == laid)
        #expect(SplitCloseGeometry.frame(laidOut: laid, strip: strip, master: 0) == strip)
        #expect(SplitCloseGeometry.frame(laidOut: laid, strip: strip, master: 0.5) == CGRect(x: 412, y: 24, width: 76.5, height: 74))
        // Out of range values are held at the ends.
        #expect(SplitCloseGeometry.frame(laidOut: laid, strip: strip, master: 1.3) == laid)
    }

    @Test func theCircleStandsAboveTheRailsTopTab() {
        let circle = SplitCloseGeometry.circle(railTop: CGRect(x: 881, y: 435, width: 44, height: 58), size: 44, gap: 12)
        #expect(circle == CGRect(x: 881, y: 379, width: 44, height: 44))
    }

    /// C104 (D280 (3), D279 (1)): the tabs go as a train. At every point of the way, both ways, they are in their
    /// order (the first tab the furthest toward the player), none steps back as the glass goes on, each leaves and
    /// reaches its rail slot with no speed, and all are at their ends when the glass is.
    @Test func theTabsKeepTheirOrderAllTheWay() {
        let count = 5
        var before = [CGFloat](repeating: 0, count: count)
        for step in 0...1000 {
            let master = CGFloat(step) / 1000
            let now = (0..<count).map { SplitCloseGeometry.carProgress(master, index: $0, count: count) }
            for index in 1..<count { #expect(now[index] <= now[index - 1] + 1e-9) }
            for index in 0..<count { #expect(now[index] >= before[index] - 1e-9) }
            before = now
        }
        for index in 0..<count {
            #expect(SplitCloseGeometry.carProgress(0, index: index, count: count) == 0)
            #expect(abs(SplitCloseGeometry.carProgress(1, index: index, count: count) - 1) < 1e-9)
            // No speed at the rail's slot: a thousandth of the way on, less than a hundredth of that covered.
            let late = SplitCloseGeometry.carGap * CGFloat(index)
            #expect(SplitCloseGeometry.carProgress(late + 0.001, index: index, count: count) < 0.00001 + 0.001 * 0.01)
        }
        // On a close the last tab is home first: the glass still 5 % out, the last of four has landed, the first hasn't.
        #expect(SplitCloseGeometry.carProgress(0.05, index: 3, count: 4) == 0)
        #expect(SplitCloseGeometry.carProgress(0.05, index: 0, count: 4) > 0)
    }

    /// C100: after the hand-over a car lands from where it was drawn, at its own speed toward the slot, never away.
    @Test func aCarLandsFromWhereItWasDrawn() {
        // 10 pt from the slot, moving toward it at 100 pt/s: the whole way left, falling 10 times its length a second.
        let landing = SplitCloseGeometry.landing(residual: CGPoint(x: -6, y: 8), speed: CGPoint(x: 60, y: -80))
        #expect(landing.share == 1 && abs(landing.velocity + 10) < 0.001)
        // Moving away from it: no speed carried.
        #expect(SplitCloseGeometry.landing(residual: CGPoint(x: -6, y: 8), speed: CGPoint(x: -60, y: 80)).velocity == 0)
        // Already there: nothing to land.
        #expect(SplitCloseGeometry.landing(residual: CGPoint(x: 0.1, y: 0.2), speed: .zero) == (0, 0))
    }

    /// C103: a car is its tab's icon, not its button. At the whole width the bar lays a tab out as an icon with its
    /// name beside it (the icon 27 pt left of the button's middle, logged on the stand-in), beside the player with the
    /// name under it; the rail has the icon alone, in its button's middle.
    @MainActor @Test func aCarIsItsTabsIcon() {
        // The whole width's kind: 90 x 36, the icon in its leading 36 pt.
        let wide = UIView(frame: CGRect(x: 200, y: 10, width: 90, height: 36))
        let holder = UIView(frame: CGRect(x: 4, y: 0, width: 82, height: 36))
        let icon = UIImageView(frame: CGRect(x: 0, y: 4, width: 28, height: 28))
        holder.addSubview(icon)
        holder.addSubview(UILabel(frame: CGRect(x: 32, y: 8, width: 50, height: 20)))
        wide.addSubview(holder)
        #expect(SplitTrain.iconOffset(in: wide) == CGPoint(x: -27, y: 0))
        // The train's own move on the button doesn't count.
        wide.transform = CGAffineTransform(translationX: 300, y: -40)
        #expect(SplitTrain.iconOffset(in: wide) == CGPoint(x: -27, y: 0))
        // Beside the player: the name under the icon.
        let tall = UIView(frame: CGRect(x: 0, y: 0, width: 64, height: 54))
        tall.addSubview(UIImageView(frame: CGRect(x: 18, y: 6, width: 28, height: 28)))
        tall.addSubview(UILabel(frame: CGRect(x: 0, y: 36, width: 64, height: 14)))
        #expect(SplitTrain.iconOffset(in: tall) == CGPoint(x: 0, y: -7))
        // The rail: the icon alone; and a button with no icon moves by its middle.
        let alone = UIView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        alone.addSubview(UIImageView(frame: CGRect(x: 11, y: 11, width: 28, height: 28)))
        #expect(SplitTrain.iconOffset(in: alone) == .zero)
        #expect(SplitTrain.iconOffset(in: UIView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))) == .zero)
    }
}
