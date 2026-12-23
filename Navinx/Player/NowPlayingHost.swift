import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI
import UIKit

/// What's inside the full-screen presentation: now playing, grown out of the mini-player and dragged back
/// into it (`PlayerOpening`).
struct NowPlayingHost: View {
    @Environment(PlayerOpening.self) private var transition
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The half it opens to on the Duo's inner display (C30 bug 17); nil for the whole window.
    @Environment(\.nowPlayingArea) private var area
    /// The inner display's full screen (C84); nil in the full-screen presentation.
    @Environment(DuoFullScreen.self) private var fullScreen: DuoFullScreen?
    /// Pages are laid over the tabs (Settings), the mini-player and the circle under them (C103).
    @Environment(\.nowPlayingLandsUnderPages) private var landsUnderPages
    /// The Duo's mini-player fold: where a close beside the app lands (C90, D272), and whether a circle is coming
    /// back after a posture change.
    @Environment(DuoChrome.self) private var duoChrome: DuoChrome?

    /// 0 in the mini-player, 1 open.
    @State private var progress: CGFloat = 0
    /// How far the page is dragged down.
    @State private var drag: CGFloat = 0
    @State private var isClosing = false
    /// True while the page springs back to rest after a short pull or a grab mid-close: `drag` is
    /// already 0 then, but the page is still drawn moved and scaled (C66).
    @State private var isSettling = false
    /// The page's own frame in the window (its safe area) and the window's.
    @State private var pageFrame: CGRect = .zero
    @State private var window: CGRect = .zero
    /// Beside the app, while a finger swipes the page right (C89): the split's value it took the page at.
    @State private var swipeBase: CGFloat?
    /// The swipe in hand took the page mid-flight (C103): let go to close, it lands where that flight was aimed.
    @State private var swipeKeepsAim = false
    /// This host, for the drags it hands the grabber (`PlayerOpening.ClosingDrags.owner`).
    @State private var hostID = UUID()
    /// When the close under way began (C104 part 2): the tap that began it isn't a tap to take it back.
    @State private var closeBegan = Date.distantPast

    /// The Duo's split: the page slides in beside the app rather than growing out of the mini-player (C83).
    private var isBeside: Bool { area != nil }
    private var isFullScreen: Bool { isBeside && fullScreen?.isOn == true }
    /// Where the open and the close are: beside the app the split's one value (C89), else the page's own.
    private var shownProgress: CGFloat { isBeside ? transition.splitProgress : progress }

    var body: some View {
        let covers = NowPlayingCovers.cached(for: player.currentSong?.coverArt, client: account.client)
        NowPlayingView()
            .modifier(NowPlayingMorphEffect(
                progress: shownProgress,
                drag: drag,
                // (Before the first measure, the area or the window as UIKit has it: a fold's slide draws from its
                // first frame, C95.)
                window: window.width > 1 ? window : (area ?? UIKitTabBar.controller?.view.window?.bounds ?? .zero),
                page: pageFrame.width > 1 ? pageFrame : firstPageFrame,
                capsule: capsuleFrame,
                miniArt: miniArtFrame,
                miniArtRadius: transition.miniArtRadius,
                cover: transition.coverFrame,
                coverScale: player.isPlaying ? 1 : 0.86,
                coverImage: covers.cover,
                backdrop: covers.tiny,
                coverArt: player.currentSong?.coverArt,
                crossFades: reduceMotion,
                isBeside: isBeside,
                coverInPage: transition.coverInPage,
                fliesBeside: fliesBeside,
                foldEdge: foldEdge
            ))
            // Measured outside the drawing's offset and scale (C83: the split's slide moves the page sideways
            // from its first frame), and only at rest. Not while it springs back either: each frame of that
            // would move the anchor, backdrop and clip it is drawn with.
            .background {
                Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    guard drag == 0, !isClosing, !isSettling else { return }
                    pageFrame = frame
                    // The whole window, safe areas and all (a view that ignores them here still reported the
                    // safe area's frame), or the Duo's half.
                    window = area ?? UIKitTabBar.controller?.view.window?.bounds ?? frame
                }
            }
            .gesture(DownwardPan(isEnabled: canDrag, leadingEdge: leadingEdge, trailingEdge: pullLimit, onChange: dragged, onEnd: letGo))
            // Beside the app, a swipe to the right closes it too (C89, the owner's ask; the split view only).
            .gesture(RightwardPan(
                isEnabled: canSwipe,
                isMoving: transition.isSplitMoving,
                leadingEdge: leadingEdge,
                guards: { [transition] in Array(transition.swipeGuards.values) },
                onBegin: swipeBegan,
                onChange: swiped,
                onEnd: swipeEnded
            ))
            // A tap while it's closing brings it back, the way a grab mid-flight does in Apple Music.
            .simultaneousGesture(TapGesture().onEnded {
                if isClosing, Date.now.timeIntervalSince(closeBegan) > 0.25 { reopen() }
            }, isEnabled: isClosing)
            .presentationBackground(.clear)
            .onAppear(perform: open)
            // The full-screen bar's grabber hands its drags right and down on to these (C97).
            .onAppear {
                transition.closingDrags = .init(
                    owner: hostID,
                    canSwipe: { canSwipe }, canPull: { canDrag },
                    swipeBegan: swipeBegan, swiped: swiped, pulled: dragged,
                    swipeEnded: swipeEnded, pullEnded: letGo
                )
            }
            .onDisappear { if transition.closingDrags?.owner == hostID { transition.closingDrags = nil } }
            #if DEBUG
            .onAppear { NSLog("DuoState host appears beside=%d", isBeside ? 1 : 0) }
            .onDisappear {
                NSLog("DuoState host goes beside=%d", isBeside ? 1 : 0)
                if isBeside { UITestHooks.playerBackdrop = nil }
            }
            #endif
            // Beside the app, gone with a posture change (C83): the app's half goes with it, so a later split
            // narrows it again with its own slide rather than at once.
            // (Not under the fold's slide, which the cover display's page has begun already, C95.)
            .onDisappear { if isBeside, transition.foldSlide != .outOfSplit { transition.setSplit(0) } }
            .onChange(of: transition.closeRequests) { close(velocity: 0) }
            .onChange(of: drag != 0 || isClosing || isSettling || swipeBase != nil) { _, isMoving in transition.isMoving = isMoving }
            #if DEBUG
            .task { await reverseIfAsked() }
            #endif
    }

    /// Only the player's page drags, and on a phone not in landscape (Flutter's and 1.1's, kept by D275). The Duo
    /// drags turned too, its chevron gone (C91, D273), and in its full screen (C104, D280 (5): a swipe down there
    /// closes into the mini-player; its bar still takes it back to the half).
    private var canDrag: Bool {
        // (Not during a fold's slide, C95; never on a phone.)
        guard transition.foldSlide == nil, transition.isOnPlayerPage, !isClosing, swipeBase == nil else { return false }
        if !isDuo && window.width > window.height { return false }
        return isBeside ? transition.splitProgress == 1 && !transition.isSplitMoving : progress == 1
    }

    /// Beside the app, where the player's page begins across the window now (its half's leading edge, further right
    /// while it slides); nil over the whole window. C103: a pull or a swipe that starts left of it is the app's. The
    /// pans sit on a view that sees the whole window's touches, and filmed once, a drag down on the app's half (its
    /// page scrolled, the finger going back up the page) pulled the player down and closed it while the page stood
    /// still; the left side that stopped scrolling (C92) reads the same.
    private var leadingEdge: () -> CGFloat? {
        guard isBeside, window.width > 1 else { return { nil } }
        let area = window
        return { [transition] in area.minX + (1 - min(max(transition.splitProgress, 0), 1)) * area.width }
    }

    /// In full screen with the queue or the lyrics beside the column (C104): a pull that starts on that page, right
    /// of the hinge, scrolls it; left of it, on the column, it pulls the player down. Nil elsewhere.
    private var pullLimit: () -> CGFloat? {
        guard isFullScreen, fullScreen?.aside != nil, window.width > 1 else { return { nil } }
        let hinge = window.minX + DuoSplit.hinge(in: window.size)
        return { hinge }
    }

    /// The Duo: beside the app on the inner display, or the cover display's strip down one side of the page (no
    /// phone has that, `DuoPlayerPlan.strip`).
    private var isDuo: Bool {
        isBeside || DuoPlayerPlan.strip(leading: pageFrame.minX - window.minX, trailing: window.maxX - pageFrame.maxX) != nil
    }

    /// The swipe to the right (C89): beside the app only, not in full screen (there a drag on the bar goes back to
    /// the half), on the player's page, not while pulled down; at rest, or mid-flight to take it back.
    private var canSwipe: Bool {
        guard isBeside, transition.foldSlide == nil, !isFullScreen, transition.isOnPlayerPage, drag == 0, !isSettling else { return false }
        return transition.splitProgress == 1 || transition.isSplitMoving
    }

    /// Beside the app the cover flies from the mini-player's art to its place and back, on the split's value (C89):
    /// from the player's page only (another page's cover isn't on the display), not in full screen, and only with
    /// a mini-player to fly from (none after a fold or an unfold, `PlayerOpening.readPlayerBar`).
    private var fliesBeside: Bool {
        // (C103: nor while Settings covers the tabs and what the cover would fly into: filmed, it landed on
        // Settings' page and vanished there.)
        // (C104: in full screen too, where only a close moves the split: the swipe down flies it home, D280 (5).)
        isBeside && transition.isOnPlayerPage && transition.miniArtFrame.width > 1 && !landsUnderPages
    }

    /// During a fold's or an unfold's slide (C95), the player's leading edge in the window; nil otherwise.
    private var foldEdge: CGFloat? {
        guard transition.foldSlide != nil else { return nil }
        return FoldSlide.edge(progress: transition.splitProgress, hinge: transition.foldSlideHinge)
    }

    /// The page's frame before its first measure (C104): its area less the window's safe area on the window's own
    /// edges, as SwiftUI will lay it out. A page carried across a fold or an unfold draws from its first frame (C95),
    /// and with no frame yet its backdrop stood a half off for that frame, the display's other half bare (C103's
    /// "one black frame" on the unfold).
    private var firstPageFrame: CGRect {
        // (The Duo's only: a phone draws its first frame as in 1.1.)
        guard UIKitTabBar.isDuo, let bounds = UIKitTabBar.controller?.view.window?.bounds,
              let insets = UIKitTabBar.controller?.view.window?.safeAreaInsets else { return .zero }
        let area = area ?? bounds
        let left = area.minX < 1 ? insets.left : 0
        let right = area.maxX > bounds.maxX - 1 ? insets.right : 0
        return CGRect(x: area.minX + left, y: area.minY + insets.top, width: max(area.width - left - right, 0),
                      height: max(area.height - insets.top - insets.bottom, 0))
    }

    /// Where the page shrinks into: the mini-player's capsule, or the foot of the screen without one.
    private var capsuleFrame: CGRect {
        let frame = transition.capsuleFrame
        guard frame.width > 1 else {
            return CGRect(x: window.midX - 120, y: window.maxY - 120, width: 240, height: 56)
        }
        return frame
    }

    private var miniArtFrame: CGRect {
        let frame = transition.miniArtFrame
        guard frame.width > 1 else {
            return CGRect(x: capsuleFrame.minX + 10, y: capsuleFrame.midY - 18, width: 36, height: 36)
        }
        return frame
    }

    private func open() {
        drag = 0
        transition.isBeside = isBeside
        // Carried across a posture change (C83: the Duo folded or unfolded with the player open): it's open
        // already, so it stays open in its new place with no open animation (C89: beside the app too, the app's
        // half shown at once; the chrome plays its own change from `isCarriedAcross`). The mini-player's frames
        // read before are of the other display.
        if transition.hasOpened {
            // C95 (D275 (1)): with motion, the change plays as one slide on the split's value instead, put in place by
            // the app at the posture change (`MainTabView`): unfolded, the player narrows from the whole inner display
            // to its half as the app's half slides in from the left; folded from the half, it widens to the whole cover
            // display as the app slides away off the left.
            withTransaction(\.disablesAnimations, true) {
                progress = 1
                if isBeside, transition.foldSlide == nil { transition.setSplit(1) }
                transition.isCarriedAcross = true
            }
            transition.forgetPlayerBar()
            guard !reduceMotion else { return }
            // As the open does, the page's first, costly frames pass before the slide starts.
            Task { @MainActor in
                await DuoSplitChrome.frames(2)
                transition.runFoldSlide()
            }
            return
        }
        progress = isBeside ? 1 : 0
        transition.hasOpened = true
        // One frame for the page to lay out and report its cover, then it grows (or slides in beside the app,
        // which narrows with it, C83). Beside the app it waits until the page has been drawn (off the window's
        // edge), so its first, costly frame passes while the mini-player still shows.
        Task { @MainActor in
            if isBeside { await DuoSplitChrome.frames(2) } else { await Task.yield() }
            guard !isClosing else { return }
            if isBeside {
                if reduceMotion {
                    DuoSplitChrome.crossFade()
                    transition.setSplit(1)
                } else {
                    DuoSplitChrome.opening()
                    transition.moveSplit(to: 1)
                }
                return
            }
            withAnimation(openAnimation) { progress = 1 }
        }
    }

    private func reopen() {
        #if DEBUG
        NSLog("DuoState close taken back by a tap")
        #endif
        isClosing = false
        isSettling = true
        if isBeside {
            transition.isWidening = false
            DuoSplitChrome.reopening()
            // From wherever the close had got to, its speed turned round (C89).
            transition.moveSplit(to: 1)
        }
        withAnimation(openAnimation) {
            if !isBeside { progress = 1 }
            drag = 0
        } completion: {
            guard !isClosing else { return }
            isSettling = false
        }
    }

    private var openAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.45, bounce: 0)
    }

    /// Back into the mini-player; `velocity` is the finger's, down, in points a second. Beside the app
    /// `splitVelocity` is a swipe's speed as the split's (C89); without either the split keeps the speed it has
    /// (a close during the open turns it round).
    /// `landing`: beside the app, where the gesture sends it (C90, D272).
    private func close(velocity: CGFloat, splitVelocity: CGFloat? = nil, landing: PlayerOpening.SplitLanding? = nil) {
        guard !isClosing else { return }
        #if DEBUG
        NSLog("DuoState close asked beside=%d", isBeside ? 1 : 0)
        #endif
        // A close during a fold's slide starts from where the slide goes (C95).
        transition.endFoldSlide()
        isClosing = true
        closeBegan = .now
        isSettling = false
        // The bar may have folded or come back since it opened. (On the Duo's inner display the mini-player
        // is off while the player is open; the frame read at the open stays, which is where it comes back.)
        transition.readPlayerBar()
        if isBeside {
            prepareLanding(landing)
            closeBeside(velocity: velocity, splitVelocity: splitVelocity)
            return
        }
        // C90 (C87's note): opened from the Duo's circle and carried across a fold and an unfold, the circle folds
        // back 0.35 s after the rail returns; a close meanwhile waits for it (at most 0.6 s) rather than going
        // into the mini-player the circle then replaces.
        guard transition.foldedCircle == nil, duoChrome?.refoldPending == true else {
            return closeIntoBar(velocity: velocity)
        }
        Task { @MainActor in
            for _ in 0..<30 where transition.foldedCircle == nil {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard isClosing else { return }
            transition.readPlayerBar()
            closeIntoBar(velocity: velocity)
        }
    }

    /// Back into the mini-player (or the circle) the page grew from.
    private func closeIntoBar(velocity: CGFloat) {
        let animation: Animation
        if reduceMotion {
            animation = .easeInOut(duration: 0.2)
        } else {
            // The finger's speed as a share of the way left to go, per second.
            let remaining = max(capsuleFrame.minY - (window.minY + drag), 120)
            animation = .interpolatingSpring(.init(duration: 0.45, bounce: 0), initialVelocity: max(velocity, 0) / remaining)
        }
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            progress = 0
        } completion: {
            guard isClosing else { return }
            isClosing = false
            drag = 0
            transition.finishClosing()
        }
    }

    /// Beside the app (C90, D272): a swipe down lands in the mini-player, a swipe sideways in the circle, a close the
    /// app asks for in what is there. The fold is set at once while the player covers it, and the cover flies back
    /// to the place it lands in (the circle is hidden beside the app, so its place is the one last seen).
    private func prepareLanding(_ asked: PlayerOpening.SplitLanding?) {
        let chrome = duoChrome
        let isFolded = chrome?.isFolded == true
        if aim(asked ?? (isFolded ? .circle : .miniPlayer)) {
            if !isFolded { chrome?.foldAtOnce(accessory: miniPlace) }
        } else if let chrome, isFolded || chrome.stage != DuoChrome.Stage.none {
            chrome.reset()
        }
    }

    /// The mini-player's place at rest: where its copy slides back in, and where a later unfold melts out to.
    private var miniPlace: CGRect? {
        SplitMiniReturn.shared.place ?? duoChrome.flatMap { $0.accessoryFrame.width > 1 ? $0.accessoryFrame : nil }
    }

    /// Aims the close at `landing` (C103): where the cover flies back to, and whether the mini-player's copy slides
    /// in, without touching the fold itself. True when it lands in the circle (there is one to land in).
    /// A swipe sideways is aimed as the finger takes the page at rest: decided only when the finger let go, the
    /// cover flew toward the mini-player's art under the finger and jumped onto the circle's way at the release, and
    /// the mini-player's copy slid in for a close that ends in the circle, vanishing at its end.
    @discardableResult
    private func aim(_ landing: PlayerOpening.SplitLanding) -> Bool {
        if landing == .circle, let chrome = duoChrome, chrome.hasRail,
           let circle = DuoSplitChrome.circlePlace(lastSeen: transition.lastCircle) {
            SplitMiniReturn.shared.landsInCircle = true
            transition.landBeside(circle: circle)
            return true
        }
        SplitMiniReturn.shared.landsInCircle = false
        if let mini = miniPlace { transition.landBeside(capsule: mini) }
        return false
    }

    /// Beside the app the page slides out to the right as the app widens, on the split's spring (C83, C89).
    private func closeBeside(velocity: CGFloat, splitVelocity: CGFloat?) {
        if reduceMotion {
            // Reduce Motion beside the app: one cross-fade of the whole window, the app widened under it.
            DuoSplitChrome.crossFade()
            transition.setSplit(0)
            isClosing = false
            drag = 0
            transition.finishClosing()
            DuoSplitChrome.reset()
            return
        }
        transition.isWidening = true
        DuoSplitChrome.closing { [transition] in transition.isWidening = false }
        // A flick down starts the slide out at some of its speed.
        let flick: CGFloat? = velocity > 0 ? -min(velocity, 3000) / max(window.width, 1) : nil
        transition.moveSplit(to: 0, velocity: splitVelocity ?? flick) {
            guard isClosing else { return }
            isClosing = false
            drag = 0
            // (Beside the app, the rail fades back in once the app has its whole width: `DuoSplitChrome`.)
            transition.finishClosing()
            // C90: the mini-player always comes back, a train or none.
            DuoSplitChrome.closeEnded()
        }
    }

    private func dragged(_ translation: CGFloat) {
        drag = max(translation, 0)
    }

    private func letGo(_ velocity: CGFloat) {
        if NowPlayingMorph.closes(drag: drag, velocity: velocity, height: window.height) {
            close(velocity: velocity, landing: .miniPlayer)
        } else {
            isSettling = true
            withAnimation(.spring(duration: 0.35, bounce: 0)) {
                drag = 0
            } completion: {
                // A new pull meanwhile keeps `drag` off 0, which keeps the measuring off by itself.
                isSettling = false
            }
        }
    }

    // MARK: The swipe to the right beside the app (C89)

    /// A finger takes the page: from rest, or mid-flight, where the spring had it (a close taken back).
    private func swipeBegan() {
        let base = transition.holdSplit()
        // C103: from rest a swipe sideways lands in the circle (D272), aimed from its first movement; a page taken
        // mid-flight (an open, or a close on its way) keeps the way that flight was on.
        swipeKeepsAim = isClosing || base < 0.999
        if isClosing {
            isClosing = false
            transition.isWidening = false
            DuoSplitChrome.reopening()
        }
        if !swipeKeepsAim { aim(.circle) }
        swipeBase = base
    }

    private func swiped(_ translation: CGFloat) {
        guard let swipeBase else { return }
        transition.splitProgress = SplitSwipe.progress(base: swipeBase, translation: translation, width: window.width)
    }

    private func swipeEnded(_ velocity: CGFloat) {
        guard swipeBase != nil else { return }
        swipeBase = nil
        let speed = SplitSwipe.springVelocity(fingerVelocity: velocity, width: window.width)
        if SplitSwipe.closes(progress: transition.splitProgress, velocity: velocity) {
            let kept: PlayerOpening.SplitLanding = SplitMiniReturn.shared.landsInCircle ? .circle : .miniPlayer
            close(velocity: 0, splitVelocity: speed, landing: swipeKeepsAim ? kept : .circle)
        } else {
            transition.moveSplit(to: 1, velocity: speed)
        }
    }

    #if DEBUG
    /// `-UITestSplitReverse` (C89, for films): beside the app, 2 s after the open a close taken back a third of the
    /// way (as a tap does), 2 s later a swipe to the right drawn by hand that's let go short (it springs back),
    /// then one let go past a third (it closes).
    private func reverseIfAsked() async {
        // `-UITestSplitClose down|side` (C90, for films): beside the app, 2.5 s after the open it closes as the
        // swipe down (into the mini-player) or the swipe sideways (into the circle) would.
        if isBeside, let way = UserDefaults.standard.string(forKey: "UITestSplitClose") {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            if way == "side" {
                close(velocity: 0, splitVelocity: -1, landing: .circle)
            } else {
                close(velocity: 600, landing: .miniPlayer)
            }
            return
        }
        guard isBeside, ProcessInfo.processInfo.arguments.contains("-UITestSplitReverse") else { return }
        func pause(_ seconds: Double) async -> Bool {
            try? await Task.sleep(for: .seconds(seconds))
            return !Task.isCancelled
        }
        guard await pause(2.5) else { return }
        close(velocity: 0)
        guard await pause(0.15) else { return }
        reopen()
        for (reach, lets) in [(0.25, 0.0), (0.5, 400.0)] {
            guard await pause(2) else { return }
            swipeBegan()
            let width = window.width
            for step in 1...20 {
                swiped(width * reach * CGFloat(step) / 20)
                guard await pause(0.016) else { return }
            }
            swipeEnded(lets)
        }
    }
    #endif
}

/// Draws now playing at a point of its open and close; `progress` and `drag` animate.
private struct NowPlayingMorphEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var drag: CGFloat
    let window: CGRect
    let page: CGRect
    let capsule: CGRect
    let miniArt: CGRect
    /// The mini art's corners, which the flying cover's round from (round out of the Duo's circle, C82).
    let miniArtRadius: CGFloat
    let cover: CGRect?
    let coverScale: CGFloat
    let coverImage: UIImage?
    let backdrop: UIImage?
    let coverArt: String?
    let crossFades: Bool
    /// The Duo's split: slides in from the window's trailing edge to the half beside the app (C83); `progress` is
    /// then the split's value (`PlayerOpening.splitProgress`).
    let isBeside: Bool
    /// Beside the app, the big cover's frame in the page and whether a copy of it flies from the mini art (C89).
    let coverInPage: CGRect?
    let fliesBeside: Bool
    /// During a fold's or an unfold's slide, the player's leading edge in the window (C95).
    let foldEdge: CGFloat?

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, drag) }
        set {
            progress = newValue.first
            drag = newValue.second
        }
    }

    func body(content: Content) -> some View {
        // The cover's frame in this space isn't moved by the drawing (C89).
        let content = content.coordinateSpace(.named(NowPlayingMorph.pageSpace))
        if let foldEdge {
            foldSlid(content, edge: foldEdge)
        } else if isBeside {
            slid(content)
        } else if crossFades {
            content
                .environment(\.nowPlayingIsMoved, NowPlayingRestInsets.isMoved(drag: drag))
                .offset(y: drag)
                .opacity(progress)
        } else {
            morphed(content)
        }
    }

    private func morphed(_ content: some View) -> some View {
        let p = min(max(progress, 0), 1)
        let scale = NowPlayingMorph.lerp(1, NowPlayingMorph.scale(forDrag: drag, height: window.height), p)
        let shape = NowPlayingMorph.pageFrame(p: p, drag: drag, capsule: capsule, window: window)
        let radius = NowPlayingMorph.cornerRadius(p: p, drag: drag, capsule: capsule)
        // The page scales about the window's centre, like its shape.
        let anchor = UnitPoint(
            x: page.width > 0 ? (window.midX - page.minX) / page.width : 0.5,
            y: page.height > 0 ? (window.midY - page.minY) / page.height : 0.5
        )
        let isFlying = p < 1 && cover != nil
        return content
            .environment(\.nowPlayingHidesCover, isFlying)
            // Drawn moved, the page's own safe area moves with it: it holds its rest layout (C74).
            .environment(\.nowPlayingIsMoved, NowPlayingRestInsets.isMoved(drag: drag))
            .opacity(NowPlayingMorph.ramp(p, from: 0.3, to: 1))
            .scaleEffect(scale, anchor: anchor)
            .offset(y: drag * p)
            .background(alignment: .topLeading) {
                // The backdrop fills the shape first: all of the window and the capsule (on the Duo's inner
                // display the capsule runs across the app's half, outside the page, C30 bug 17).
                let behind = window.union(capsule)
                CoverWash(image: backdrop, brightness: NowPlayingCovers.brightness(of: backdrop))
                    .frame(width: behind.width, height: behind.height)
                    .offset(x: behind.minX - page.minX, y: behind.minY - page.minY)
                    .opacity(NowPlayingMorph.ramp(p, from: 0.04, to: 0.25))
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if isFlying, let cover {
                    travellingCover(cover: cover, p: p)
                }
            }
            .clipShape(WindowRect(rect: shape.offsetBy(dx: -page.minX, dy: -page.minY), cornerRadius: radius))
    }

    /// Beside the app (C83): the whole page, backdrop and all, slides in from the window's trailing edge as the
    /// app narrows to the hinge, its leading edge meeting the app's trailing one; dragged down it follows the
    /// finger and shrinks a little, as the full-screen page does. (Reduce Motion: `progress` doesn't animate
    /// here, the window cross-fades, `DuoSplitChrome.crossFade`.)
    private func slid(_ content: some View) -> some View {
        let p = min(max(progress, 0), 1)
        let scale = NowPlayingMorph.scale(forDrag: drag, height: window.height)
        let flight = besideFlight(p: p, scale: scale)
        #if DEBUG
        // `-UITestDumpCover`: where the backdrop is drawn in the window on this frame (its whole area, slid).
        UITestHooks.playerBackdrop = window.offsetBy(dx: (1 - p) * window.width, dy: 0)
        #endif
        return content
            .environment(\.nowPlayingHidesCover, flight != nil)
            .environment(\.nowPlayingIsMoved, NowPlayingRestInsets.isMoved(drag: drag))
            .clipShape(WindowRect(rect: window.offsetBy(dx: -page.minX, dy: -page.minY), cornerRadius: 0))
            .scaleEffect(scale, anchor: .center)
            .offset(y: drag)
            // C104 (D280 (2), the owner on a real Duo: a black bar down the inner display's far right edge, under the
            // clock, as split view closes). The backdrop was pulled down, shrunk and rounded with the page (as a
            // phone's page is, over the app): beside the app nothing is behind it, so the display's top and far right
            // edge and its corners showed the app's bare background, black in dark mode, from the first movement of a
            // pull down to the close's end (filmed and logged: 58 pt bare at the top and 3 pt down the right edge for
            // a 58 pt pull, the corners cut 55 pt round). Now only the page's pieces follow the finger; the backdrop
            // stays over its whole area, edge to edge, and leaves only by the slide.
            .background(alignment: .topLeading) {
                // (Cut to its area: the wash draws past its frame.)
                CoverWash(image: backdrop, brightness: NowPlayingCovers.brightness(of: backdrop))
                    .frame(width: window.width, height: window.height)
                    .clipped()
                    .offset(x: window.minX - page.minX, y: window.minY - page.minY)
                    .allowsHitTesting(false)
            }
            .offset(x: (1 - p) * window.width)
            // The cover's copy, outside the page's clip and slide: from the mini-player's art, over the app's half,
            // to its place in the page as the page slides in, on the same value (C89).
            .overlay(alignment: .topLeading) {
                if let flight {
                    coverCopy(frame: flight, p: p)
                }
            }
    }

    /// A fold's or an unfold's slide (C95): the page stands at its rest layout (the half beside the app, or the whole
    /// cover display); its backdrop, over the whole display from its leading edge, is clipped from the slide's edge to
    /// the window's end, so the player covers the display beyond the edge and the app shows before it. (Moving the
    /// page with the edge was filmed: its own pieces then left a bright band of bare backdrop beside them.)
    private func foldSlid(_ content: some View, edge: CGFloat) -> some View {
        let shown = FoldSlide.shown(edge: edge, area: window)
        let whole = FoldSlide.shown(edge: 0, area: window)
        // The page's own pieces stay in its area (beside the app, what it draws past its leading edge was never meant
        // to show); only the backdrop reaches over to the edge.
        let own = window.intersection(shown)
        return content
            .clipShape(WindowRect(rect: own.offsetBy(dx: -page.minX, dy: -page.minY), cornerRadius: 0))
            .background(alignment: .topLeading) {
                CoverWash(image: backdrop, brightness: NowPlayingCovers.brightness(of: backdrop))
                    .frame(width: whole.width, height: whole.height)
                    .mask(alignment: .topLeading) {
                        Rectangle().frame(width: shown.width, height: shown.height).offset(x: shown.minX - whole.minX)
                    }
                    .offset(x: whole.minX - page.minX, y: whole.minY - page.minY)
                    .allowsHitTesting(false)
            }
    }

    /// Where the cover's copy is beside the app at `p`: from the mini art to the big cover as the page draws it
    /// (paused smaller, scaled and moved with a drag down), straight along the split's value. Nil when it doesn't
    /// fly: at rest, or with nowhere to fly from.
    private func besideFlight(p: CGFloat, scale: CGFloat) -> CGRect? {
        guard fliesBeside, p < 1, let coverInPage, coverInPage.width > 1, page.width > 0 else { return nil }
        let rest = coverInPage.offsetBy(dx: page.minX, dy: page.minY)
        let shown = NowPlayingMorph.moved(rest, scale: flightScale, about: CGPoint(x: rest.midX, y: rest.midY), drag: 0)
        let drawn = NowPlayingMorph.moved(shown, scale: scale, about: CGPoint(x: page.midX, y: page.midY), drag: drag)
        return NowPlayingMorph.lerp(miniArt, drawn, p)
    }

    /// The cover's copy, from the mini art to the big cover, its corners too (on the open's and close's own
    /// spring, through `p`).
    private func travellingCover(cover: CGRect, p: CGFloat) -> some View {
        let shown = NowPlayingMorph.moved(
            cover,
            scale: flightScale,
            about: CGPoint(x: cover.midX, y: cover.midY),
            drag: 0
        )
        let frame = NowPlayingMorph.artFrame(p: p, drag: drag, miniArt: miniArt, cover: shown, window: window)
        return coverCopy(frame: frame, p: p)
    }

    /// What the flight scales the cover's measured frame by to get the cover as drawn: nothing. C103: the cover's
    /// frames (`cover`, `coverInPage`) are read inside its paused scale, so they come as drawn, smaller while paused
    /// already; scaled again by it (as 1.1 did), the flying copy landed at 0.86 of the cover's size and the cover
    /// showed 14 % bigger on the frame after, and the close began with the same step (filmed on the Duo's cover
    /// display, 233 pt for 272). C104 (D279 (2)): on every iPhone (filmed on an iPhone 17 Pro, paused: the same step).
    private var flightScale: CGFloat { 1 }

    /// The cover's copy at `frame`, its corners from the mini art's (round out of the Duo's circle) to the big
    /// cover's along `p`.
    private func coverCopy(frame: CGRect, p: CGFloat) -> some View {
        let radius = NowPlayingMorph.lerp(miniArtRadius, NowPlayingMorph.coverRadius * coverScale, p)
        return Group {
            if let coverImage {
                Image(uiImage: coverImage).resizable().scaledToFill()
            } else {
                AlbumArtwork(coverArt: coverArt, size: frame.width, cornerRadius: 0)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(.rect(cornerRadius: radius))
        .shadow(color: .black.opacity(0.35 * p), radius: 12 * p, y: 10 * p)
        .offset(x: frame.minX - page.minX, y: frame.minY - page.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A rounded rect given in the view's own coordinates, which may run past its bounds (into the safe area).
nonisolated private struct WindowRect: Shape {
    var rect: CGRect
    var cornerRadius: CGFloat

    func path(in _: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(cornerRadius, rect.height / 2, rect.width / 2), style: .continuous)
    }
}

extension EnvironmentValues {
    /// True while now playing's cover is flying (its copy is drawn instead).
    @Entry var nowPlayingHidesCover = false
    /// Beside the app, pages laid over the tabs cover the mini-player and the circle (C103).
    @Entry var nowPlayingLandsUnderPages = false
}

/// A pan that starts only downwards and mostly vertical, so the pages' sideways swipe, the cover's
/// fling and the sliders keep theirs. Reports the window's translation and speed, down.
private struct DownwardPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// Beside the app, where the player's page begins across the window (C103); a pan from left of it isn't its.
    var leadingEdge: () -> CGFloat? = { nil }
    /// Where the pull's own part of the page ends across the window (C104, full screen's side page); a pan from right of
    /// it isn't its.
    var trailingEdge: () -> CGFloat? = { nil }
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true
        var leadingEdge: () -> CGFloat? = { nil }
        var trailingEdge: () -> CGFloat? = { nil }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let start = pan.location(in: nil).x - pan.translation(in: nil).x
            if let edge = leadingEdge(), start < edge { return false }
            if let edge = trailingEdge(), start > edge { return false }
            let velocity = pan.velocity(in: nil)
            return velocity.y > 0 && abs(velocity.y) > abs(velocity.x)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.leadingEdge = leadingEdge
        context.coordinator.trailingEdge = trailingEdge
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .changed:
            onChange(recognizer.translation(in: nil).y)
        case .ended, .cancelled, .failed:
            onEnd(recognizer.velocity(in: nil).y)
        default:
            break
        }
    }
}

/// Beside the app, a pan that starts to the right and mostly sideways (C89): the page follows it and the app widens
/// with it. While the split's spring moves the page it starts either way, so a grab mid-flight takes it back. Not
/// where the cover's fling, the sliders or the full-screen bar start (`guards`, in the window). The paging scroll
/// view waits for it, so on the player's page a swipe right closes rather than pulling at the pages' edge.
private struct RightwardPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let isMoving: Bool
    /// Where the player's page begins across the window (C103); a pan from left of it isn't its.
    var leadingEdge: () -> CGFloat? = { nil }
    let guards: () -> [CGRect]
    let onBegin: () -> Void
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false
        var isMoving = false
        var leadingEdge: () -> CGFloat? = { nil }
        var guards: () -> [CGRect] = { [] }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            let location = pan.location(in: nil)
            let translation = pan.translation(in: nil)
            let start = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            if let edge = leadingEdge(), start.x < edge { return false }
            if guards().contains(where: { $0.contains(start) }) { return false }
            return SplitSwipe.begins(velocity: CGVector(dx: velocity.x, dy: velocity.y), isMoving: isMoving)
        }

        /// The pages' sideways scroll waits for this one to fail.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer else { return false }
            return scroll.contentSize.width > scroll.bounds.width + 1
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.isMoving = isMoving
        context.coordinator.leadingEdge = leadingEdge
        context.coordinator.guards = guards
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            onBegin()
            onChange(recognizer.translation(in: nil).x)
        case .changed:
            onChange(recognizer.translation(in: nil).x)
        case .ended, .cancelled, .failed:
            onEnd(recognizer.state == .ended ? recognizer.velocity(in: nil).x : 0)
        default:
            break
        }
    }
}
