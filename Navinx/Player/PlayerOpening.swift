import PlaybackKit
import SubsonicKit
import SwiftUI
import UIKit

// Now playing opens and closes Apple Music's way (C26, D102, D104), in place of the system's zoom (D76).
//
// One page rises out of the mini-player: its shape grows from the accessory's capsule to the whole
// screen, rounded like the display's corners on the way, while a copy of the cover flies from the mini
// art to the big cover; the backdrop fills the shape first and the controls fade in late. Dragged down
// on the player's page, it follows the finger, rounds and shrinks a little; let go past a third of the
// height or flicked down, it goes back into the mini-player the same way, else it springs back. Only the
// player's page drags (the lyrics and the queue scroll), landscape doesn't drag (Flutter's), and with
// Reduce Motion it cross-fades.
//
// It's drawn in a full-screen presentation that comes and goes with no animation of its own and a clear
// background, so the app shows behind it; that keeps now playing's dark scheme and light status bar to
// itself, its VoiceOver modal, and its sheets. The mini-player sits in the system's accessory, which
// SwiftUI's matched geometry can't reach, so only its frames are read (`PlayerBar`).
//
// On the Duo's inner display (C83, C89) the page slides in beside the app instead, and everything that moves with
// it (the page, the cover flying from the mini-player, the app's width, the chrome) reads one value,
// `splitProgress`, which a spring worked out frame by frame (`SplitSpringCurve`) or a finger writes: a drag right
// or down scrubs it, a flick settles it, and a close taken back mid-way turns round with its speed.

/// The open and close: whether the page is up, and the frames it grows from and into.
@MainActor @Observable
final class PlayerOpening {
    /// The full-screen presentation that holds the page; it shows and hides with no animation.
    private(set) var isPresented = false
    /// Bumped to ask the page to close with its animation.
    private(set) var closeRequests = 0
    /// The mini-player's capsule and its art, in the window.
    var capsuleFrame: CGRect = .zero
    var miniArtFrame: CGRect = .zero
    /// The corners of the art the cover flies from: the mini-player's, or round in the Duo's folded circle.
    var miniArtRadius: CGFloat = NowPlayingMorph.miniArtRadius
    /// The big cover's frame in the window at rest, before its paused scale.
    private(set) var coverFrame: CGRect?
    /// While a drag or a close moves the page, the cover's frame isn't at rest.
    var isMoving = false
    /// Whether the player's page is showing (the only one that drags).
    var isOnPlayerPage = true
    /// On the Duo's inner display, the app keeps the half left of the hinge: true while `splitProgress` is above 0,
    /// so it turns on with the open's first frame and off with the close's last (C83, C89).
    private(set) var isBesideApp = false
    /// How far the split is open, 0...1 (C89): one continuous value that the open's and close's spring and the
    /// drags write on every frame, and from which the page's slide, the flying cover, the app's width beside the
    /// player and the Duo chrome derive. 0 is the app at its whole width, 1 the player in the half right of the
    /// hinge. Written at once (`setSplit`) or by the spring (`moveSplit`), never inside `withAnimation`.
    var splitProgress: CGFloat {
        get {
            access(keyPath: \.splitProgress)
            return storedSplit
        }
        set {
            withMutation(keyPath: \.splitProgress) { storedSplit = newValue }
            // (C95: the unfold's slide starts at 0 with the app already in its half, sliding in; the fold's slide
            // runs on the cover display, where nothing is beside the app.)
            let beside = foldSlide.map { $0 == .intoSplit } ?? (newValue > 0)
            if beside != isBesideApp { isBesideApp = beside }
        }
    }
    @ObservationIgnored private var storedSplit: CGFloat = 0
    /// The split's spring is moving it (the open, the close, a spring back after a short swipe).
    private(set) var isSplitMoving = false
    @ObservationIgnored private var splitCurve: SplitSpringCurve?
    /// How far into its curve the spring is, and when that was last moved on. C103: its own clock, on which a late
    /// frame counts for a thirtieth of a second at most. The open's first frame is costly (the tab bar changes kind
    /// and every page is laid out narrower; logged on the stand-in: the value went from 0.02 to 0.6 across one
    /// frame, the player a third of the way in when first seen), and on the wall's clock the spring skipped what it
    /// missed; now it carries on from where it was drawn.
    @ObservationIgnored private var splitClock: CFTimeInterval = 0
    @ObservationIgnored private var splitTicked: CFTimeInterval = 0
    static let longestSplitStep: CFTimeInterval = 1.0 / 30
    @ObservationIgnored private var splitDone: (() -> Void)?
    @ObservationIgnored private var splitTicker: SplitTicker?
    /// The player was already open when the posture changed (the Duo unfolded or folded with it open), so it
    /// shows in its new place with no open animation; the chrome plays its own slide from this (C89). Cleared by
    /// the next open and by the close's end.
    var isCarriedAcross = false
    /// Carried across a fold or an unfold, the slide between the half and the whole display that is playing
    /// (C95, D275 (1)): `splitProgress` runs it, 1 the half, 0 the whole display. Nil at rest.
    private(set) var foldSlide: FoldSlideWay?
    /// Where the player's leading edge is in the split, in the window the slide plays in: the hinge on the inner
    /// display, the window's middle on the cover display.
    private(set) var foldSlideHinge: CGFloat = 0

    enum FoldSlideWay { case intoSplit, outOfSplit }
    /// The big cover's rest frame in the page's own space (`NowPlayingMorph.pageSpace`), where the cover flying
    /// beside the app lands (C89): the page's slide doesn't move it.
    private(set) var coverInPage: CGRect?
    /// Where a swipe to the right beside the app doesn't start (C89): the cover's sideways fling changes the
    /// song, the sliders scrub, the full-screen bar drags. In the window.
    @ObservationIgnored var swipeGuards: [SwipeGuard: CGRect] = [:]
    /// The window the mini-player's frames were read in, and whether they were the folded circle's: after a
    /// posture change, or once the circle has gone, they're of a place that no longer exists (C89).
    @ObservationIgnored private var barFramesWindow: CGSize?
    @ObservationIgnored private var barFramesAreCircle = false

    enum SwipeGuard: Hashable { case cover, progress, volume, fullScreenBar }

    /// The page's own closing drags, for the full-screen bar's grabber (C97): its area takes every drag that starts
    /// on it (C91 made it 48 x 420 pt), so beside the app a drag right or down there is handed on to the swipe right
    /// and the pull down, rather than ending in nothing. Set by the page's host while it shows.
    @ObservationIgnored var closingDrags: ClosingDrags?

    struct ClosingDrags {
        /// The page's host that set them (C104): only it takes them away again. A fold or an unfold with the player
        /// open shows the page's new host before the old one goes, and the old one's going took the new one's drags
        /// with it: after that the grabber's swipe right and pull down did nothing.
        let owner: UUID
        /// Whether each may start now.
        let canSwipe: () -> Bool
        let canPull: () -> Bool
        let swipeBegan: () -> Void
        /// Points to the right / down from where it started.
        let swiped: (CGFloat) -> Void
        let pulled: (CGFloat) -> Void
        /// The finger's speed when let go, in points a second.
        let swipeEnded: (CGFloat) -> Void
        let pullEnded: (CGFloat) -> Void
    }
    /// The page is drawn in the half beside the app (the Duo's split) rather than the whole window.
    var isBeside = false
    /// From the start of a close beside the app until the app has its whole width again and the side rail is
    /// back in the strip (C83): the mini-player stays away until then, rather than riding a bar still widening.
    var isWidening = false
    /// A page has opened since `open()`. A page that appears while it's true was carried across a posture
    /// change (C83: the Duo folded or unfolded with the player open) and stays open in its new place.
    var hasOpened = false
    /// The Duo's folded circle and the cover in it, in the window, while the circle stands in for the
    /// mini-player on the cover display (C82): the page grows out of it and goes back into it.
    var foldedCircle: (circle: CGRect, art: CGRect)? {
        didSet {
            if let foldedCircle, let window = UIKitTabBar.controller?.view.window?.bounds.size {
                lastCircle = (window, foldedCircle.circle)
            }
        }
    }
    /// The circle's place last seen, in that window size (C90): beside the app the circle is hidden, and a close
    /// that lands in it flies the cover back there.
    @ObservationIgnored private(set) var lastCircle: (window: CGSize, circle: CGRect)?

    /// Where a close beside the app lands (C90, D272): a swipe down puts the player back in the mini-player, a
    /// swipe sideways in the circle; a close asked by the app goes back to what is there.
    enum SplitLanding { case miniPlayer, circle }

    func open() {
        guard !isPresented else { return }
        isOnPlayerPage = true
        setSplit(0)
        isCarriedAcross = false
        foldSlide = nil
        hasOpened = false
        isWidening = false
        isMoving = false
        readPlayerBar()
        // The mini-player's place at rest, where its copy comes back at a close beside the app (C90: read on the
        // open's first frame it was already narrowing with the app, so the copy landed 100 pt off and jumped).
        if !barFramesAreCircle, capsuleFrame.width > 1 { SplitMiniReturn.shared.place = capsuleFrame }
        // C103: until a close aims elsewhere, the way back is into what it opened from (the last close's landing
        // stayed set, so an open taken back by a finger slid a mini-player's copy toward a circle, or none toward
        // the mini-player).
        SplitMiniReturn.shared.landsInCircle = barFramesAreCircle
        withTransaction(\.disablesAnimations, true) { isPresented = true }
    }

    /// Reads where the mini-player is now, from UIKit: SwiftUI's geometry inside the system's accessory
    /// goes stale when UIKit moves it (C26). The art is 10 pt in and 36 pt big, or 9 pt and 28 pt inline.
    /// With neither the circle nor the accessory showing (beside the app the accessory is off) the frames read
    /// before stay, unless they were the circle's or of another window size (a fold or an unfold since): then
    /// they're cleared, and the page closes without a cover flying to a place that isn't there (C89). On the Duo
    /// only: a phone keeps the frames read before, as in 1.1 (C94).
    func readPlayerBar() {
        let window = UIKitTabBar.controller?.view.window?.bounds.size
        if let foldedCircle {
            capsuleFrame = foldedCircle.circle
            miniArtFrame = foldedCircle.art
            miniArtRadius = foldedCircle.art.width / 2
            barFramesWindow = window
            barFramesAreCircle = true
            return
        }
        guard let capsule = UIKitTabBar.accessoryFrame() else {
            if UIKitTabBar.isDuo, barFramesAreCircle || (window != nil && barFramesWindow != window) { forgetPlayerBar() }
            return
        }
        capsuleFrame = capsule
        miniArtRadius = NowPlayingMorph.miniArtRadius
        let isInline = UIKitTabBar.isFolded
        let size: CGFloat = isInline ? 28 : 36
        miniArtFrame = CGRect(x: capsule.minX + (isInline ? 9 : 10), y: capsule.midY - size / 2, width: size, height: size)
        barFramesWindow = window
        barFramesAreCircle = false
    }

    /// Beside the app (C90): the close goes back into the circle at `circle` (hidden while the player is beside
    /// the app, so it isn't read from the circle itself).
    func landBeside(circle: CGRect) {
        capsuleFrame = circle
        miniArtFrame = DuoFoldedPlayerBar.artFrame(in: circle)
        miniArtRadius = miniArtFrame.width / 2
        barFramesWindow = UIKitTabBar.controller?.view.window?.bounds.size
        barFramesAreCircle = true
    }

    /// Beside the app (C90): the close goes back into the mini-player at `capsule`, its art 10 pt in and 36 pt big.
    func landBeside(capsule: CGRect) {
        capsuleFrame = capsule
        miniArtRadius = NowPlayingMorph.miniArtRadius
        miniArtFrame = CGRect(x: capsule.minX + 10, y: capsule.midY - 18, width: 36, height: 36)
        barFramesWindow = UIKitTabBar.controller?.view.window?.bounds.size
        barFramesAreCircle = false
    }

    /// No mini-player to grow from or go back into.
    func forgetPlayerBar() {
        capsuleFrame = .zero
        miniArtFrame = .zero
        miniArtRadius = NowPlayingMorph.miniArtRadius
        barFramesWindow = nil
        barFramesAreCircle = false
    }

    /// Closes with the animation (the chevron, a page opened from the player, the queue running out).
    func close() {
        guard isPresented else { return }
        closeRequests += 1
    }

    /// The animation has ended in the mini-player.
    func finishClosing() {
        withTransaction(\.disablesAnimations, true) {
            isPresented = false
            foldSlide = nil
            setSplit(0)
            isBeside = false
            hasOpened = false
            isCarriedAcross = false
        }
        // The host goes in this same update, so its own report of the close's end may never come.
        isMoving = false
    }

    func coverMoved(to frame: CGRect) {
        guard !isMoving, frame.width > 1 else { return }
        coverFrame = frame
    }

    func coverMoved(inPage frame: CGRect) {
        guard !isMoving, frame.width > 1, frame != coverInPage else { return }
        coverInPage = frame
    }

    // MARK: The fold's and the unfold's slide (C95)

    /// Puts the page where `way`'s slide starts, at once: unfolding, over the whole display with the app's half off
    /// the left; folding, in the half with the app's half left of it. `hinge`: where the half starts in this window.
    func prepareFoldSlide(_ way: FoldSlideWay, hinge: CGFloat) {
        foldSlideHinge = hinge
        foldSlide = way
        setSplit(way == .intoSplit ? 0 : 1)
        let beside = way == .intoSplit
        if isBesideApp != beside { isBesideApp = beside }
    }

    /// Plays the slide prepared, on the split's spring.
    func runFoldSlide() {
        guard let way = foldSlide else { return }
        moveSplit(to: way == .intoSplit ? 1 : 0) { [weak self] in self?.endFoldSlide() }
    }

    /// Ends the slide where it's going, at once (its spring's end, or a close meanwhile).
    func endFoldSlide() {
        guard let way = foldSlide else { return }
        foldSlide = nil
        setSplit(way == .intoSplit ? 1 : 0)
    }

    // MARK: The split's spring (C89)

    /// Puts the split at `value` at once, stopping its spring (a drag, Reduce Motion, a posture change).
    func setSplit(_ value: CGFloat) {
        stopSplitSpring()
        if splitProgress != value { splitProgress = value }
    }

    /// Stops the spring where it is now and returns that value: a finger takes the page from there.
    @discardableResult
    func holdSplit() -> CGFloat {
        if let curve = splitCurve {
            splitProgress = curve.state(at: splitClock).value
        }
        stopSplitSpring()
        return splitProgress
    }

    /// Springs the split to `target` from where it is, keeping its speed unless `velocity` (progress a second)
    /// is given: a close taken back mid-way turns round without a jolt. `completion` runs once it has settled
    /// there; a later move or `setSplit` drops it.
    func moveSplit(to target: CGFloat, velocity: CGFloat? = nil, completion: (() -> Void)? = nil) {
        let now = CACurrentMediaTime()
        var value = splitProgress
        var speed: CGFloat = 0
        if let curve = splitCurve {
            (value, speed) = curve.state(at: splitClock)
        }
        splitCurve = SplitSpringCurve(start: value, velocity: velocity ?? speed, target: target)
        splitClock = 0
        splitTicked = now
        splitDone = completion
        if !isSplitMoving { isSplitMoving = true }
        if splitTicker == nil {
            splitTicker = SplitTicker { [weak self] time in self?.stepSplit(at: time) }
        }
    }

    private func stepSplit(at time: CFTimeInterval) {
        guard let curve = splitCurve else { return stopSplitSpring() }
        splitClock += min(max(time - splitTicked, 0), Self.longestSplitStep)
        splitTicked = time
        let t = splitClock
        if curve.isSettled(at: t) {
            let done = splitDone
            stopSplitSpring()
            splitProgress = curve.target
            done?()
        } else {
            splitProgress = curve.state(at: t).value
        }
    }

    private func stopSplitSpring() {
        splitTicker?.stop()
        splitTicker = nil
        splitCurve = nil
        splitDone = nil
        if isSplitMoving { isSplitMoving = false }
    }
}

/// The app's width beside now playing on the Duo's inner display (C89): from all it's given at `splitProgress` 0 to
/// `narrow` (the half left of the hinge) at 1, on every frame the value changes. Only this reads the value, so the
/// tabs' root isn't drawn again on each frame.
struct SplitAppWidth: ViewModifier {
    let opening: PlayerOpening
    let isOn: Bool
    let narrow: CGFloat
    /// Behind the full-screen player the app is moved this far left, times the split's value (C84, C90).
    var fullScreenShift: CGFloat = 0
    /// The Duo's strip on the window's trailing edge, which the app's frame reaches into by itself (C104 part 2); 0
    /// on a phone, whose frame takes its safe areas in as it always did.
    var strip: CGFloat = 0

    func body(content: Content) -> some View {
        // A fold's or an unfold's slide (C95): the app keeps its width (its half on the inner display, the whole
        // cover display) and slides with the player's leading edge.
        let slides = opening.foldSlide != nil
        SplitNarrowing(
            progress: isOn || slides ? opening.splitProgress : 0, narrow: narrow, shift: fullScreenShift, strip: strip,
            slideHinge: slides ? opening.foldSlideHinge : nil, keepsWidth: !isOn
        ) { content }
    }
}

/// Tells `action` the split's value on every frame it changes (N105). Only this reads it, so what it's put on isn't
/// drawn again with it.
struct FollowsSplit: ViewModifier {
    let opening: PlayerOpening
    let action: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: opening.splitProgress) { _, progress in action(progress) }
    }
}

/// The player's backdrop where the player is during a fold's slide on the cover display (C95), under the page, which
/// covers it once presented: from the slide's edge to the window's end. Only this reads the value each frame.
struct FoldSlideStandIn: View {
    let opening: PlayerOpening
    let coverArt: String?
    let client: SubsonicClient?

    var body: some View {
        let backdrop = NowPlayingCovers.cached(for: coverArt, client: client).tiny
        let edge = FoldSlide.edge(progress: opening.splitProgress, hinge: opening.foldSlideHinge)
        CoverWash(image: backdrop, brightness: NowPlayingCovers.brightness(of: backdrop))
            .mask { Rectangle().padding(.leading, edge) }
            .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Takes all the room it's offered and lays its one view out from the leading edge, `progress` of the way from
/// that width to `narrow`.
///
/// C104 part 2 (the owner's picture of a real Duo, 1.1.1 (7): as split view closes, every shelf of the page stops
/// 84 pt short of the display's far edge and the strip under the rail shows only the page's background, until the
/// cards pop in). The app widened from the half to its safe area's width, 84 pt short of the window, and only
/// took the strip in on the close's very last frame, while the player's edge had been uncovering the strip for the
/// last fifth of the way (filmed on the stand-in: the shelf cut at 594 of 678 pt for half a second, then whole). Now
/// the app's own frame goes all the way: from the half to the whole window, `strip` included, so its trailing
/// edge is the player's leading edge at every frame. Its pages keep to the safe area as the frame enters the
/// strip (UIKit gives them that much inset), and their shelves run on under the rail as they do at rest.
private struct SplitNarrowing: Layout {
    let progress: CGFloat
    let narrow: CGFloat
    /// Animated with full screen's own change (C84's slide away under it).
    var shift: CGFloat
    /// The window's strip beyond the room offered (the safe area), which the view is laid out into.
    var strip: CGFloat = 0
    /// During a fold's or an unfold's slide (C95): the hinge the app's trailing edge meets at 1; it moves left by
    /// what's left of it, at `narrow` beside the player or at its whole width (`keepsWidth`) on the cover display.
    var slideHinge: CGFloat? = nil
    var keepsWidth = false

    var animatableData: CGFloat {
        get { shift }
        set { shift = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let whole = bounds.width + strip
        if let slideHinge {
            let width = keepsWidth ? whole : narrow
            let origin = CGPoint(x: bounds.minX - FoldSlide.appShift(progress: progress, hinge: slideHinge), y: bounds.minY)
            for subview in subviews {
                subview.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: bounds.height))
            }
            return
        }
        let width = progress > 0 ? NowPlayingMorph.lerp(whole, narrow, min(progress, 1)) : whole
        let origin = CGPoint(x: bounds.minX - shift * min(max(progress, 0), 1), y: bounds.minY)
        for subview in subviews {
            subview.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

/// Calls `step` on every display frame with the time that frame will be shown, until stopped.
@MainActor
private final class SplitTicker: NSObject {
    private let step: (CFTimeInterval) -> Void
    private var link: CADisplayLink?

    init(step: @escaping (CFTimeInterval) -> Void) {
        self.step = step
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.runsAtFullRate()
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        step(link.targetTimestamp)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}

/// The geometry of the morph, kept apart so it can be tested.
nonisolated enum NowPlayingMorph {
    /// The display's corner radius on the iPhone 17 Pro (UIKit's is private).
    static let displayCornerRadius: CGFloat = 55
    /// Past this share of the height, or faster than `closeSpeed` (pt/s), a drag closes the page.
    static let closeShare: CGFloat = 1.0 / 3.0
    static let closeSpeed: CGFloat = 800
    /// How small the page gets while dragged.
    static let smallestScale: CGFloat = 0.94
    static let miniArtRadius: CGFloat = 9
    static let coverRadius: CGFloat = 16
    /// The page's own coordinate space, outside the drawing's slide and scale (C89).
    static let pageSpace = "nowPlayingPage"

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    static func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: lerp(a.minX, b.minX, t),
            y: lerp(a.minY, b.minY, t),
            width: lerp(a.width, b.width, t),
            height: lerp(a.height, b.height, t)
        )
    }

    /// 0 before `start`, 1 after `end`, straight in between.
    static func ramp(_ t: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        min(max((t - start) / (end - start), 0), 1)
    }

    /// How small the page is when dragged down by `drag` points in a window `height` tall: it reaches
    /// `smallestScale` at half the height.
    static func scale(forDrag drag: CGFloat, height: CGFloat) -> CGFloat {
        guard height > 0 else { return 1 }
        return 1 - (1 - smallestScale) * min(max(drag, 0) / (height / 2), 1)
    }

    /// `rect` as the page's scale and offset move it: scaled about `centre`, then moved down by `drag`.
    static func moved(_ rect: CGRect, scale: CGFloat, about centre: CGPoint, drag: CGFloat) -> CGRect {
        CGRect(
            x: centre.x + (rect.minX - centre.x) * scale,
            y: centre.y + (rect.minY - centre.y) * scale + drag,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    /// Whether letting go closes the page.
    static func closes(drag: CGFloat, velocity: CGFloat, height: CGFloat) -> Bool {
        drag > height * closeShare || velocity > closeSpeed
    }

    /// The page's shape at progress `p` (0 in the mini-player, 1 open) and a drag: from the capsule to
    /// the window, moved with the drag.
    static func pageFrame(p: CGFloat, drag: CGFloat, capsule: CGRect, window: CGRect) -> CGRect {
        let scale = scale(forDrag: drag, height: window.height)
        let open = moved(window, scale: scale, about: CGPoint(x: window.midX, y: window.midY), drag: drag)
        return lerp(capsule, open, p)
    }

    /// The flying cover's frame at progress `p`: from the mini art to the big cover, moved with the drag.
    static func artFrame(p: CGFloat, drag: CGFloat, miniArt: CGRect, cover: CGRect, window: CGRect) -> CGRect {
        let scale = scale(forDrag: drag, height: window.height)
        let open = moved(cover, scale: scale, about: CGPoint(x: window.midX, y: window.midY), drag: drag)
        return lerp(miniArt, open, p)
    }

    /// The page's corner radius: the capsule's, the display's on the way and while dragged, and none at
    /// rest (the display's own corners round it then).
    static func cornerRadius(p: CGFloat, drag: CGFloat, capsule: CGRect) -> CGFloat {
        if p >= 1 { return displayCornerRadius * min(max(drag, 0) / 40, 1) }
        return lerp(capsule.height / 2, displayCornerRadius, p)
    }
}
