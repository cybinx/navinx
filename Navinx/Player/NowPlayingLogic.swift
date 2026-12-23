import CoreGraphics
import Foundation

/// Flutter `_buildPortraitLayout`'s sizes. `width` and `height` are the whole screen, safe areas
/// included; `top` and `bottom` are the safe areas.
nonisolated struct NowPlayingMetrics {
    let width: CGFloat
    let height: CGFloat
    let top: CGFloat
    let bottom: CGFloat

    var isSmall: Bool { height < 720 }
    var isTinyScreen: Bool { height < 620 }
    private var gapScale: CGFloat { min(max((height - 620) / 280, 0), 1) }

    /// From the top of the safe area down to the artwork's space. With no top inset the buttons sit 22 pt
    /// down and are 38 pt high, so their bottom is at 60: the artwork's space starts 8 pt under that, whatever
    /// its own vertical padding (C17). Phones only: the Duo's page has its own layout (C84, C91's top band);
    /// phones keep 1.1's top bar and cover (D275).
    var topBarGap: CGFloat {
        top > 0 ? (isSmall ? 46 : 52) : 68 - artVertical
    }

    var artHorizontal: CGFloat {
        if width > 480 { return min(max((width - 380) / 2, 32), 120) }
        return width < 360 ? 24 : 32
    }

    var artVertical: CGFloat { isTinyScreen ? 2 : (isSmall ? 4 : 8) }
    var titleVertical: CGFloat { 4 + 6 * gapScale }
    var sliderBottom: CGFloat { isSmall ? 4 : 6 + 8 * gapScale }
    var controlsBottom: CGFloat { isTinyScreen ? 4 : (isSmall ? 6 : 8 + 10 * gapScale) }

    /// From the bottom actions down to the bottom of the safe area.
    var bottomActions: CGFloat {
        bottom > 0 ? 4 : (isSmall ? 6 : 10 + 6 * gapScale)
    }
}

/// Now playing's top bar keeps its two buttons out of a rounded display corner (C30 bug 18). A phone always
/// has a safe area on the top or the sides, which keeps them clear; the iPhone Duo's displays have neither
/// where the status bar runs down the side strip, so landscape's chevron, 8 pt from the top and 12 pt from a
/// bare side, had its outer edge cut by the corner's curve (about 60 pt on the inner display). Such a side gets
/// `cornerClearance` more, which leaves about 5 pt. No public API gives the display's corner radius, so it's
/// a constant, measured from the Duo's masked pictures (`simctl io … screenshot --mask=black`). The bottom
/// row's outer buttons are 78 pt or more from a side in every layout, outside the corner, so it's unchanged.
nonisolated enum NowPlayingCorners {
    static let cornerClearance: CGFloat = 16

    /// The top bar's distance from each side of the page. `leadingIsHinge`: the page's leading side is the
    /// Duo's hinge (the half beside the app, C30 bug 17), not a corner of the display.
    static func topBarSides(
        top: CGFloat,
        leading: CGFloat,
        trailing: CGFloat,
        isLandscape: Bool,
        leadingIsHinge: Bool = false
    ) -> (leading: CGFloat, trailing: CGFloat) {
        let side: CGFloat = isLandscape ? 12 : 18
        guard top == 0 else { return (side, side) }
        return (
            side + (leading == 0 && !leadingIsHinge ? cornerClearance : 0),
            side + (trailing == 0 ? cornerClearance : 0)
        )
    }
}

// `PlayerTime`, `ScrubDrag` and `CoverLuminance` are `AppCore`'s since M5 (the Mac draws with them too).

/// The Duo's split as one value (C89): `PlayerOpening.splitProgress`, 0 with the app at its whole width and 1 with
/// now playing in the half right of the hinge. The open and the close are a spring on it with no bounce, the
/// curve of SwiftUI's `.spring(duration: 0.45, bounce: 0)`, worked out here so the value is known on every frame:
/// a drag can take it from wherever it is, and a close taken back carries its speed into the open.
nonisolated struct SplitSpringCurve: Equatable, Sendable {
    /// The spring's duration, as SwiftUI's (the open's and close's everywhere else in the app).
    static let duration: Double = 0.45

    let start: CGFloat
    /// Progress a second at the start.
    let velocity: CGFloat
    let target: CGFloat

    private var omega: Double { 2 * .pi / Self.duration }

    /// The value and its speed `t` seconds after the start: critically damped, x(t) = target + (a + b t) e^(-ωt).
    func state(at t: Double) -> (value: CGFloat, velocity: CGFloat) {
        let t = max(t, 0)
        let a = Double(start - target)
        let b = Double(velocity) + omega * a
        let decay = exp(-omega * t)
        let value = Double(target) + (a + b * t) * decay
        let speed = (b - omega * (a + b * t)) * decay
        return (CGFloat(value), CGFloat(speed))
    }

    /// Close enough to stop: within half a percent of the target (2.4 pt of the inner display's half) and barely
    /// moving. C97: a thousandth kept the close creeping its last 6 pt for 0.2 s (logged) before the app had its
    /// whole width and the tab bar became the rail, which read as the train stuck just short of its places.
    func isSettled(at t: Double) -> Bool {
        let (value, speed) = state(at: t)
        return abs(value - target) < 0.005 && abs(speed) < 0.1
    }
}

/// The swipe that closes now playing beside the app (C89: a swipe to
/// the right closes it too, not only one down), only in the split's half, on the player's page. It follows the finger: the page
/// slides right and the app widens with it; let go past a third of the half or flicked right it closes, flicked
/// back or short of a third it springs back.
nonisolated enum SplitSwipe {
    /// Past this share of the half, or faster than `closeSpeed` (pt/s) to the right, letting go closes.
    static let closeShare: CGFloat = 1.0 / 3.0
    static let closeSpeed: CGFloat = 800
    /// The finger never takes the app all the way back: at 0 the bar would change kind under it (the side rail
    /// returns only once the close has ended).
    static let lowest: CGFloat = 0.04

    /// Whether a pan starts the swipe: sideways more than up or down, and to the right while the page is at
    /// rest. While the open or the close moves it, either way: a grab mid-flight takes it from there.
    static func begins(velocity: CGVector, isMoving: Bool) -> Bool {
        guard abs(velocity.dx) > abs(velocity.dy) else { return false }
        return isMoving || velocity.dx > 0
    }

    /// The split's value with the finger `translation` points right of where it took the page at `base`.
    static func progress(base: CGFloat, translation: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return base }
        return min(max(base - translation / width, lowest), 1)
    }

    /// Whether letting go at `progress` with the finger's speed (`velocity`, pt/s, right positive) closes.
    static func closes(progress: CGFloat, velocity: CGFloat) -> Bool {
        if velocity > closeSpeed { return true }
        if velocity < -closeSpeed { return false }
        return progress < 1 - closeShare
    }

    /// The finger's speed as the split's: right is toward 0.
    static func springVelocity(fingerVelocity: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return -fingerVelocity / width
    }
}

/// Folding or unfolding the Duo with the split open (C95, D275 (1)): one slide on the split's value
/// (`PlayerOpening.splitProgress`, 1 with the player in the half right of the hinge, 0 with it over the whole
/// display), the open's spring. Folding, on the cover display, the player widens from where the half was (the
/// window's middle) to all of it as the app slides away off the left; unfolding, on the inner display, the player
/// narrows from all of it to its half as the app's half slides in from the left. The app's trailing edge stays on
/// the player's leading edge all the way. The page isn't laid out again on each frame: it stands at its rest layout,
/// and its backdrop and clip reach the edge.
nonisolated enum FoldSlide {
    /// The player's leading edge in the window at `progress`, `hinge` being where it is in the split.
    static func edge(progress: CGFloat, hinge: CGFloat) -> CGFloat {
        min(max(progress, 0), 1) * hinge
    }

    /// How far the app is moved left at `progress`: all of the hinge's distance at 0 (off the left), none at 1.
    static func appShift(progress: CGFloat, hinge: CGFloat) -> CGFloat {
        (1 - min(max(progress, 0), 1)) * hinge
    }

    /// What the player covers in a window whose player's own area is `area`: from the edge to the area's end.
    static func shown(edge: CGFloat, area: CGRect) -> CGRect {
        CGRect(x: edge, y: area.minY, width: max(area.maxX - edge, 0), height: area.height)
    }
}
