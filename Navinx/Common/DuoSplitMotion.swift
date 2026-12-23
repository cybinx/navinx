import AppCore
import SwiftUI
import UIKit

// The Duo's inner display, now playing beside the app (C83; D128's split, C30 bug 17; slides since C88). Opening,
// the page slides in from the window's trailing edge over the half right of the hinge while the app narrows to the
// half left of it, both in the open's one spring; closing runs it back. SwiftUI animates the app's frame frame by
// frame, so its pages, headers and covers reflow smoothly. The chrome moves with it, and nothing fades (C88, the
// owner: "more of a sliding animation"; "like a train"):
// - The tab bar is a train (`SplitTrain`): its glass slides as one unit between the side rail's place (or the
//   whole width's bar) and the bottom of the left half, and each tab's icon follows it as a car of its own, a
//   little later than the one ahead, landing with a small jiggle. Everything is worked out each frame from one
//   progress (the split's own value, `PlayerOpening.splitProgress`, C97), so a close taken back mid-way, or a
//   drag, just turns the train round.
// - The toolbar's buttons and the title fly between the strip and the half's navigation bar (`ToolbarFlight`).
// - The mini-player's picture slides off toward the incoming page at the open; at the close the mini-player slides
//   back in (`SplitMiniReturn`, the app's own copy) while the system's is held out of sight.
// - Folding and unfolding with the player open (`carried`): the player slides between the half and the whole display
//   and the app's half slides with it, its chrome at rest (C95, `FoldSlide`); from the inner display's full screen
//   the player stays where it is and the chrome plays the train in from (or out to) the hinge.
// With Reduce Motion the whole change is one 0.2 s cross-fade of a picture of the window (`crossFade`).
//
// Beside the player, scrolling a page down shrinks the bar to 0.70 (`TabBarShrinkRule`), so more of the page
// shows; only reaching the top restores it (C92). Only in that half: the phone, the cover display and
// the inner display without the player keep D74's behaviour.

/// N105: the app's own motion at the display's full rate. A display link that names no rate is given 60 frames a second
/// on a 120 Hz iPhone; and none goes past 60 unless the Info.plist says so (`CADisableMinimumFrameDurationOnPhone`,
/// `Config/Navinx-Info.plist`).
extension CADisplayLink {
    func runsAtFullRate() {
        preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
    }
}

/// The tab bar and the strip around the split's open and close (UIKit).
///
/// Measured on iOS 27.2 (C83, C88): UIKit lays the tab view out at every frame of the app's spring (the bar's width
/// follows it), and the bar's kind changes on the frame where the app leaves or reaches the window's trailing
/// edge. The bar's glass (`_UITabBarItemPlatterView`) is centred in the bar; each tab is two `_UITabButton`s (the
/// plain icon in a clipping `ContentView`, the tinted one in `SelectedContentView`, shown through the selection's
/// lens, `_UILiquidLensView`). A transform on a button sticks through UIKit's layout and moves only its icon; the
/// bar's `sublayerTransform` moves glass, lens and icons as one.
@MainActor
enum DuoSplitChrome {
    /// How small the bar gets while scrolled beside the player.
    static let shrunkScale: CGFloat = 0.70

    /// Run at the close's end, once the app has its whole width and the rail stands in the strip again
    /// (`PlayerOpening.isWidening`).
    private static var railIsBack: (@MainActor () -> Void)?

    /// The split's progress last seen (`apply`): which way it's going, and how far the train has come (C97).
    private(set) static var lastProgress: CGFloat = 0

    /// The split's progress moved (`PlayerOpening.splitProgress`, written on every frame by the open's and the
    /// close's spring and by drags): the chrome follows it. Its way (toward the half or back) sets where the
    /// train heads; the train itself follows the app's width frame by frame. `halfWidth`: the bar's width beside
    /// the player.
    static func apply(progress: CGFloat, halfWidth: CGFloat) {
        let last = lastProgress
        lastProgress = progress
        guard !UIAccessibility.isReduceMotionEnabled else { return reset() }
        guard let tabs = UIKitTabBar.controller, let window = tabs.view.window else { return }
        // C103: with pages laid over the tabs (Settings) the tabs' own chrome is out of sight, and stays so: no
        // train, no ride of the toolbar or the title. (Filmed with Settings open beside the player: on a close the
        // tab icons, History and the gear rode out past Settings' edge into the strip and vanished there at the end.)
        guard pagesOverTabs() == nil else {
            SplitTrain.current?.stop()
            return
        }
        let target: CGFloat
        if progress >= 1 {
            target = 1
        } else if progress <= 0 {
            target = 0
        } else if progress != last {
            target = progress > last ? 1 : 0
        } else {
            return
        }
        if let train = SplitTrain.current, train.target == target { return }
        if target > 0.5 {
            // From the whole width (not a close taken back): the pictures of what the open's first frame takes away.
            if SplitTrain.current == nil, last <= 0 { openingPictures(tabs: tabs, window: window) }
        } else {
            // (C103: a bar shrunk by the page's scroll grows back with the train's way, `SplitTrain.shrinkScale`; it
            // was put back to its full size here at once, a third bigger on the close's first frame, filmed.)
            SplitMiniReturn.shared.closing()
        }
        SplitTrain.run(toward: target, carried: false, halfWidth: halfWidth, tabs: tabs) { finished(opens: target > 0.5) }
    }

    /// The Duo folded or unfolded with the player open: the player stays as it is (no open animation), the app's
    /// half appears or goes at once, and the chrome slides in from the hinge (`into` true) or out to it.
    /// C95 (D275 (1)): when the player slides between the half and the whole display (`slides`, `FoldSlide`), the
    /// app's half slides as one piece with it, its chrome at rest in it, so no train runs; only which way the split
    /// was last is kept for the next close.
    static func carried(into split: Bool, halfWidth: CGFloat, slides: Bool = false) {
        guard !slides else {
            reset()
            lastProgress = split ? 1 : 0
            return
        }
        guard !UIAccessibility.isReduceMotionEnabled, let tabs = UIKitTabBar.controller else { return reset() }
        ToolbarFlight.current?.finish()
        SplitMiniReturn.shared.cancel()
        lastProgress = split ? 1 : 0
        SplitTrain.run(toward: split ? 1 : 0, carried: true, halfWidth: halfWidth, tabs: tabs) {}
    }

    /// UIKit's animations off for the next `frames` frames (C95: the full-screen page's presentation after a fold, and
    /// its dismissal after an unfold).
    static func withoutUIKitAnimations(frames count: Int) {
        UIView.setAnimationsEnabled(false)
        Task { @MainActor in
            await frames(count)
            UIView.setAnimationsEnabled(true)
        }
    }

    /// The train has come to rest at `opens`' end.
    private static func finished(opens: Bool) {
        // (Back beside the player, a close taken back: the bar as the page's scroll has it.)
        guard !opens else { return DuoSplitShrink.shared.restore() }
        let back = railIsBack
        railIsBack = nil
        back?()
        SplitMiniReturn.shared.trainHome()
    }

    /// The open's first frame (called by now playing before its spring): nothing to do here since C88, the train
    /// starts from `apply(progress:halfWidth:)`.
    static func opening() {}

    /// The close's start (called by now playing): `railIsBack` runs once the rail is back (the mini-player returns
    /// then). The train itself runs from `apply(progress:halfWidth:)`.
    static func closing(railIsBack: @escaping @MainActor () -> Void) {
        ToolbarFlight.current?.finish()
        guard UIKitTabBar.controller != nil, !UIAccessibility.isReduceMotionEnabled else {
            shrink(false, animated: false)
            return railIsBack()
        }
        self.railIsBack = railIsBack
    }

    /// The close beside the app has ended (C90: after a close with no train, e.g. carried across a posture change,
    /// the mini-player never came back). Whatever waits for the train is let go if none is running; a running
    /// train ends by itself.
    static func closeEnded() {
        guard SplitTrain.current == nil else { return }
        let back = railIsBack
        railIsBack = nil
        back?()
        SplitMiniReturn.shared.trainHome()
    }

    /// Where the Duo's circle stands at rest in this window (C90): the last one seen, or worked out from the rail's
    /// top tab as the open found it. Nil if neither is known.
    static func circlePlace(lastSeen: (window: CGSize, circle: CGRect)?) -> CGRect? {
        guard let window = UIKitTabBar.controller?.view.window?.bounds.size else { return nil }
        if let lastSeen, lastSeen.window == window { return lastSeen.circle }
        guard let rail = railTop, rail.window == window else { return nil }
        return SplitCloseGeometry.circle(railTop: rail.frame, size: DuoFoldedPlayerBar.circleSize, gap: DuoFoldedPlayerBar.railGap)
    }

    /// The rail's top tab as the open found it (in the window).
    private static var railTop: (window: CGSize, frame: CGRect)?

    /// A close taken back (a tap while it runs): the train turns round by itself (`apply`).
    static func reopening() {
        railIsBack = nil
    }

    /// Puts the chrome back as it is at rest, at once (a posture change with no player, Reduce Motion).
    static func reset() {
        SplitTrain.current?.stop()
        ToolbarFlight.current?.finish()
        endToolbarFollow()
        SplitMiniReturn.shared.cancel()
        let back = railIsBack
        railIsBack = nil
        back?()
        if let tabs = UIKitTabBar.controller, let chrome = chrome(in: tabs) {
            chrome.layer.removeAllAnimations()
            chrome.alpha = 1
        }
        shrink(false, animated: false)
    }

    /// The open's first frame: the strip's toolbar buttons stay pictured where they were until their own flight
    /// takes over, and a picture of the mini-player slides off toward the incoming page (the system takes the
    /// accessory away on that frame). The toolbar's buttons and the title fly to the half's navigation bar.
    private static func openingPictures(tabs: UITabBarController, window: UIWindow) {
        ToolbarFlight.current?.finish()
        let strip = stripRect(in: window)
        let leaving = toolbarGlass(in: window).filter { strip.contains($0.centre) }.sorted { $0.frame.minY < $1.frame.minY }
        // The strip above the rail (the toolbar's buttons; the rail's own icons are the train's cars).
        var toolbarStrip = strip
        if let rail = UIKitTabBar.railTopButtonFrame() { toolbarStrip.size.height = max(rail.minY - 4, 0) }
        var stripPicture: UIView?
        if toolbarStrip.width > 1, toolbarStrip.height > 1, !leaving.isEmpty,
           let picture = window.resizableSnapshotView(from: toolbarStrip, afterScreenUpdates: false, withCapInsets: .zero) {
            picture.frame = tabs.view.convert(toolbarStrip, from: window)
            picture.isUserInteractionEnabled = false
            tabs.view.addSubview(picture)
            stripPicture = picture
        }
        if let mini = UIKitTabBar.accessoryFrame(),
           let picture = window.resizableSnapshotView(from: mini, afterScreenUpdates: false, withCapInsets: .zero) {
            picture.frame = tabs.view.convert(mini, from: window)
            picture.isUserInteractionEnabled = false
            tabs.view.addSubview(picture)
            SplitTrain.pendingMiniPicture = (picture, window.bounds.maxX - mini.minX)
        }
        // Where the toolbar's buttons and the title go back to at the close (C90: the close moves them there along
        // the split's value, the open played backwards).
        // C97: each button's own place too (the strip's capsules share one glass, so `leaving` holds one).
        let buttons = barButtons(in: window, within: toolbarStrip).map { $0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: window) }
        // C99: the title's text (its label), not its control: the ride draws the text itself.
        stripToolbar = (window.bounds.size, leaving.map(\.centre), buttons.sorted { $0.y < $1.y }, leaving.map(\.frame),
                        navigationTitle(in: tabs.view, window: window).flatMap { SplitTitleRide.laidOutLabel(of: $0.view, in: window) })
        if let rail = SplitTrain.railTop(in: tabs) { railTop = (window.bounds.size, rail) }
        guard !leaving.isEmpty else { return }
        // C98: the open is the close played forwards: the train's `followToolbar` draws the buttons, their glass and
        // the title along the split's value from their strip places (C83's flight sprang them on its own schedule,
        // from History's place only). Kept out of sight until first drawn there, so they never show at their new
        // place at once; the strip's picture goes on that frame.
        let platters = navigationPlatters(in: window)
        for view in platters { view.alpha = 0 }
        fadedPlatters = platters
        toolbarFound = {
            stripPicture?.removeFromSuperview()
            showPlatters()
        }
        // If they're never found, the picture goes once the page has slid over the strip.
        openings += 1
        let opening = openings
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ToolbarFlight.lookFor))
            if opening == openings { onToolbarFound() }
        }
    }

    /// Opens so far (a late look-out of an earlier open leaves a later one alone).
    private static var openings = 0

    /// The navigation bar's platters kept transparent until the open first draws its buttons (`followToolbar`).
    private static var fadedPlatters: [UIView] = []

    private static func showPlatters() {
        for view in fadedPlatters { view.alpha = 1 }
        fadedPlatters = []
    }

    /// The strip's toolbar buttons (their capsules' centres, top to bottom) and the title as the open found them,
    /// in this window size: where the close takes them back to.
    private static var stripToolbar: (window: CGSize, centres: [CGPoint], buttons: [CGPoint], frames: [CGRect], title: CGRect?)?
    /// What the close has moved: the navigation bar's capsules and its title.
    private static var following: [UIView] = []

    /// One frame of the split's move, either way (C90 the close, C98 the open too): the navigation bar's buttons, their
    /// glass and its title are drawn `master` of the way from the strip (0) to where UIKit lays them out beside the
    /// player (1), so they leave or arrive in the strip with the app's first or last frame and the strip's own take
    /// their place there. Their place moves with the app's width, so it's measured afresh each frame. False without
    /// a record from the open in this window (carried across a posture change).
    @discardableResult
    static func followToolbar(master: CGFloat) -> Bool {
        guard !UIAccessibility.isReduceMotionEnabled, let tabs = UIKitTabBar.controller, let window = tabs.view.window,
              let record = stripToolbar, record.window == window.bounds.size else { return false }
        // Measured where UIKit has them, without this frame's move.
        for view in following { view.transform = .identity }
        following = []
        let found = toolbarGlass(in: window, faded: fadedPlatters).filter(\.isInNavigationBar).sorted { $0.frame.minX < $1.frame.minX }
        // C97: beside the player one capsule holds History and the gear side by side; in the strip they stand one
        // under the other. Each button goes to its own place in the strip.
        // C98: and the glass round them goes from the strip's capsule to the bar's, its shape too (C97 moved the
        // capsule's holder to the middle of the strip's places, so the buttons left their wide capsule on the way).
        var strips = (record.buttons.isEmpty ? record.centres : record.buttons)[...]
        var drawn = 0
        for glass in found {
            guard !strips.isEmpty else { break }
            let buttons = barButtons(in: glass.view, within: glass.frame)
            guard !buttons.isEmpty else { continue }
            let count = min(buttons.count, strips.count)
            let targets = Array(strips.prefix(count))
            strips = strips.dropFirst(count)
            // The strip's capsule these buttons stand in at rest (one round both, or one each, joined).
            let stripFrame = record.frames.filter { frame in targets.contains { frame.insetBy(dx: -2, dy: -2).contains($0) } }
                .reduce(CGRect.null) { $0.union($1) }
            let from = stripFrame.isNull ? glass.frame.offsetBy(dx: targets[0].x - glass.centre.x, dy: targets[0].y - glass.centre.y) : stripFrame
            // The buttons are drawn only inside their glass (SwiftUI draws them through it), so the glass itself goes:
            // its shape is set to the frame on the way between the strip's capsule and its own.
            var shift = CGVector.zero
            let capsules = glassInteractions(in: glass.view)
            if capsules.count == 1 {
                ToolbarGlassShape.shared.reshape(holder: glass.view, laidOut: glass.frame,
                                                 to: SplitCloseGeometry.frame(laidOut: glass.frame, strip: from, master: master), window: window)
                SplitTrain.current?.watchToolbar(capsules[0])
            } else {
                // C97's way when another capsule shares the glass (a Back button's): the glass moves as one piece to
                // the middle of the buttons' strip places.
                let middle = CGPoint(x: targets.map(\.x).reduce(0, +) / CGFloat(count), y: targets.map(\.y).reduce(0, +) / CGFloat(count))
                shift = SplitCloseGeometry.towardStrip(laidOut: glass.centre, strip: middle, master: master)
                glass.view.layer.removeAllAnimations()
                glass.view.transform = CGAffineTransform(translationX: shift.dx, y: shift.dy)
                following.append(glass.view)
                unclipAncestors(of: glass.view)
            }
            for (index, button) in buttons.prefix(count).enumerated() {
                let laidOut = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
                let move = SplitCloseGeometry.towardStrip(laidOut: laidOut, strip: targets[index], master: master)
                button.layer.removeAllAnimations()
                button.transform = CGAffineTransform(translationX: move.dx - shift.dx, y: move.dy - shift.dy)
                following.append(button)
                unclipAncestors(of: button)
            }
            drawn += 1
        }
        if drawn > 0 { onToolbarFound() }
        followTitle(master: master)
        return true
    }

    /// The title's frame of the ride (C99, `SplitTitleRide`): the selected tab's own bar only (C98). Run from the
    /// train's first drawing, before its cars are found, so the open never shows the title at its new size first.
    static func followTitle(master: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled, let tabs = UIKitTabBar.controller, let window = tabs.view.window,
              let record = stripToolbar, record.window == window.bounds.size, let to = record.title,
              let title = navigationTitle(in: tabs.view, window: window), title.frame.height > 1 else { return }
        SplitTitleRide.shared.follow(control: title.view, window: window, strip: to, master: master)
        unclipAncestors(of: title.view)
    }

    /// Where the close leaves the title: the whole width's frame the open found it at.
    static var titleHome: CGRect? {
        guard let record = stripToolbar, let window = UIKitTabBar.controller?.view.window, record.window == window.bounds.size else { return nil }
        return record.title
    }

    /// The open's first frames: run once the navigation bar's buttons are first drawn by `followToolbar` (the
    /// strip's picture goes, the bar's platters show).
    private static var toolbarFound: (() -> Void)?

    private static func onToolbarFound() {
        let found = toolbarFound
        toolbarFound = nil
        found?()
    }

    /// The glass capsules (`UIPlatformGlassInteractionView`) a signed-distance glass holder draws.
    private static func glassInteractions(in holder: UIView) -> [UIView] {
        var found: [UIView] = []
        func walk(_ view: UIView) {
            guard !view.isHidden else { return }
            if String(describing: type(of: view)) == "UIPlatformGlassInteractionView" {
                found.append(view)
                return
            }
            view.subviews.forEach(walk)
        }
        walk(holder)
        return found
    }

    /// The bar buttons drawn inside `holder`'s capsule at `frame` (in the window), left to right.
    private static func barButtons(in holder: UIView, within frame: CGRect) -> [UIView] {
        var found: [UIView] = []
        let over = pagesOverTabs()
        func walk(_ view: UIView) {
            guard view !== over, !view.isHidden else { return }
            if String(describing: type(of: view)) == "_UIButtonBarButton" {
                let centre = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                if frame.insetBy(dx: -2, dy: -2).contains(centre) { found.append(view) }
                return
            }
            view.subviews.forEach(walk)
        }
        walk(holder)
        return found.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// The pages laid over the tabs (Settings, `OverTabsStack`), if any. C103: their own bar's buttons aren't the
    /// tabs' (filmed with Settings open beside the player: the close took Settings' Back button for History and
    /// rode its glass across the page's title toward the strip).
    /// Only those pages: a menu, a sheet or an alert that happens to be up is presented too (by a controller further
    /// up, in another style), and a close started from a menu ("Go to Artist") keeps its train.
    private static func pagesOverTabs() -> UIView? {
        var controller: UIViewController? = UIKitTabBar.controller
        while let current = controller {
            if let presented = current.presentedViewController, presented.presentingViewController === current,
               presented.modalPresentationStyle == .overCurrentContext, !presented.isBeingDismissed {
                return presented.viewIfLoaded
            }
            controller = current.parent
        }
        return nil
    }

    /// Views whose clipping `followToolbar` lifted (C97: the navigation bar's holders clip at the app's edge, so the
    /// buttons vanished on their way into the strip), put back with `endToolbarFollow`.
    private static var unclippedToolbar: [UIView] = []

    private static func unclipAncestors(of view: UIView) {
        var holder = view.superview
        while let current = holder, !(current is UIWindow) {
            if current.clipsToBounds, !unclippedToolbar.contains(where: { $0 === current }) {
                current.clipsToBounds = false
                unclippedToolbar.append(current)
            }
            holder = current.superview
        }
    }

    /// The close's last frame (or a train ended): what `followToolbar` moved is put back. `closed`: the close's end,
    /// where the title stays at the whole width's frame until UIKit lays it out there (C99).
    static func endToolbarFollow(closed: Bool = false) {
        for view in following { view.transform = .identity }
        following = []
        SplitTitleRide.shared.end(holdAt: closed ? titleHome : nil)
        ToolbarGlassShape.shared.restore()
        SplitTrain.current?.watchToolbar(nil)
        onToolbarFound()
        for view in unclippedToolbar { view.clipsToBounds = true }
        unclippedToolbar = []
    }

    /// The close's end: the navigation bar's buttons, last seen at `from`, fly back into the strip.
    static func toolbarHome(from lastSeen: [CGPoint]) {
        guard !lastSeen.isEmpty, let window = UIKitTabBar.controller?.view.window else { return }
        let strip = stripRect(in: window)
        ToolbarFlight.start(
            from: lastSeen,
            faded: [],
            targets: { toolbarGlass(in: window).filter { strip.contains($0.centre) }.sorted { $0.frame.minY < $1.frame.minY } }
        )
    }

    /// The navigation bar's buttons as drawn now (the close watches them to fly them home from there).
    static func navigationButtonCentres() -> [CGPoint] {
        guard let window = UIKitTabBar.controller?.view.window else { return [] }
        return toolbarGlass(in: window).filter(\.isInNavigationBar).sorted { $0.frame.minX < $1.frame.minX }.map(\.centre)
    }

    /// The width of the view that holds the bar (the app's, with its leading safe area): the bar's own, across.
    static func tabContainerWidth(_ tabs: UITabBarController) -> CGFloat {
        chrome(in: tabs)?.bounds.width ?? tabs.view.bounds.width
    }

    /// The tab bar controller's view that holds the bar, the rail and the accessory, and no page.
    private static func chrome(in tabs: UITabBarController) -> UIView? {
        var view: UIView? = tabs.tabBar
        while let current = view, current.superview !== tabs.view {
            view = current.superview
        }
        return view === tabs.tabBar ? nil : view
    }

    /// Reduce Motion: a picture of the window as it is now, over everything, fading out while the change
    /// happens under it.
    static func crossFade(duration: TimeInterval = 0.2) {
        guard let window = UIKitTabBar.controller?.view.window,
              let picture = window.snapshotView(afterScreenUpdates: false) else { return }
        picture.frame = window.bounds
        picture.isUserInteractionEnabled = false
        window.addSubview(picture)
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut]) {
            picture.alpha = 0
        } completion: { _ in
            picture.removeFromSuperview()
        }
    }

    /// The bar smaller, its glass's foot where it was (beside the player, scrolled down), or back. Not while the
    /// train runs (it moves the bar's drawing then).
    static func shrink(_ isShrunk: Bool, animated: Bool = true) {
        guard SplitTrain.current == nil, let bar = UIKitTabBar.controller?.tabBar else { return }
        let scale = isShrunk ? shrunkScale : 1
        let holder = barHolder(of: bar)
        // Scaled about the bar's middle, then moved down so the glass's foot (the tab buttons' bottom, above the
        // home indicator's room) stays put. No view's frame is touched (UIKit lays them out); only what the holder
        // draws is scaled.
        let transform = TabBarShrinkRule.transform(
            scale: scale, bar: bar.bounds.size, foot: glassFoot(in: bar),
            middle: SplitTrain.layoutCentre(bar, in: holder), holder: holder.bounds
        )
        guard !CATransform3DEqualToTransform(holder.layer.sublayerTransform, transform) else { return }
        guard animated, !UIAccessibility.isReduceMotionEnabled else {
            holder.layer.sublayerTransform = transform
            return
        }
        UIView.animate(springDuration: 0.45, bounce: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            holder.layer.sublayerTransform = transform
        }
    }

    /// The view whose drawing the shrink scales: the one that holds the bar and its glass together
    /// (`_UIBottomTabBarGroupView` on iOS 27.2). N105: it was the bar's own layer, and the glass of the selection's lens,
    /// lifted under a finger, then came out scaled twice (filmed: about half its size at 0.70, narrower than its tab, the
    /// icons in it cut off and too big). Scaled with what holds it all, the lens is the big bar's at 0.70.
    private static func barHolder(of bar: UITabBar) -> UIView {
        var view: UIView = bar
        while let above = view.superview, !(above is UIWindow) {
            if String(describing: type(of: above)).contains("BottomTabBarGroupView") { return above }
            view = above
        }
        return bar
    }

    /// A train starts: the shrink is drawn by the bar itself from here (the train's `sublayerTransform`), the same size at
    /// the same place, and the holder is left as laid out. Returns how small the bar is drawn (1 when it isn't shrunk).
    static func handShrinkToTrain(_ bar: UITabBar) -> CGFloat {
        let holder = barHolder(of: bar)
        let scale = holder.layer.sublayerTransform.m11
        guard holder !== bar else { return scale > 0.05 && scale < 0.999 ? scale : 1 }
        holder.layer.removeAnimation(forKey: "sublayerTransform")
        holder.layer.sublayerTransform = CATransform3DIdentity
        guard scale > 0.05, scale < 0.999 else { return 1 }
        let middle = CGPoint(x: bar.bounds.midX, y: bar.bounds.midY)
        bar.layer.sublayerTransform = TabBarShrinkRule.transform(
            scale: scale, bar: bar.bounds.size, foot: glassFoot(in: bar), middle: middle, holder: bar.bounds
        )
        return scale
    }

    /// The bottom of the bar's tab buttons, in the bar (its glass ends there; the bar's bounds go on under it to
    /// the window's foot). The bar's height if none is laid out.
    private static func glassFoot(in bar: UITabBar) -> CGFloat {
        var foot: CGFloat = 0
        func visit(_ view: UIView) {
            if view is UIControl, String(describing: type(of: view)).contains("TabButton") {
                foot = max(foot, view.convert(view.bounds, to: bar).maxY)
                return
            }
            view.subviews.forEach(visit)
        }
        visit(bar)
        return foot > 1 ? foot : bar.bounds.height
    }

    /// The toolbar's buttons as drawn: each button's glass (one capsule may hold several), in the window.
    /// `faded`: views made transparent here on purpose, looked into all the same.
    private static func toolbarGlass(in window: UIWindow, faded: [UIView] = []) -> [ToolbarGlass] {
        var found: [ToolbarGlass] = []
        let transparent = Set(faded.map(ObjectIdentifier.init))
        let over = pagesOverTabs()
        func walk(_ view: UIView) {
            guard view !== over, !view.isHidden, view.alpha > 0.01 || transparent.contains(ObjectIdentifier(view)) else { return }
            if String(describing: type(of: view)) == "_UIButtonBarButton" {
                var glass: UIView = view
                var isInNavigationBar = false
                var next = view.superview
                var depth = 0
                while let current = next, depth < 12 {
                    let name = String(describing: type(of: current))
                    if glass === view, name.contains("GlassInteractionView") { glass = current }
                    if name.hasPrefix("NavigationBarPlatter") || name.hasPrefix("PlatterContainerHostingView<NavigationBar") { isInNavigationBar = true }
                    next = current.superview
                    depth += 1
                }
                // The glass itself is drawn from the shapes of a container above the capsules (a layer of
                // signed distances on iOS 27.2): moved with it, the glass moves with its buttons. One container
                // may hold the leading capsule (Back) too; it's moved as the trailing one is.
                var holder: UIView? = glass.superview
                while let current = holder, String(describing: type(of: current.layer)) != "SDFLayer" { holder = current.superview }
                let moved = holder ?? glass
                let frame = glass.convert(glass.bounds, to: window)
                let match = ToolbarGlass(view: moved, frame: frame, isInNavigationBar: isInNavigationBar)
                if let index = found.firstIndex(where: { $0.view === moved }) {
                    if frame.maxX + frame.maxY > found[index].frame.maxX + found[index].frame.maxY { found[index] = match }
                } else if frame.width > 1 {
                    found.append(match)
                }
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(window)
        return found
    }

    /// The shown navigation bar's title (it's drawn bigger in the half beside the player than beside the strip).
    /// C98: looked for under the tab bar controller's view only (not in a page presented over it), the topmost
    /// (the shown tab's bar).
    private static func navigationTitle(in space: UIView, window: UIWindow) -> (view: UIView, frame: CGRect)? {
        var found: [UIView] = []
        func walk(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if String(describing: type(of: view)) == "_UINavigationBarTitleControl", view.bounds.width > 1 {
                found.append(view)
                return
            }
            view.subviews.forEach(walk)
        }
        walk(space)
        guard let title = found.min(by: { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }) else { return nil }
        return (title, title.convert(title.bounds, to: window))
    }

    /// The navigation bars' holders of their button capsules (not their titles), as shown now.
    private static func navigationPlatters(in window: UIWindow) -> [UIView] {
        var found: [UIView] = []
        let over = pagesOverTabs()
        func walk(_ view: UIView) {
            guard view !== over, !view.isHidden, view.alpha > 0.01 else { return }
            if String(describing: type(of: view)).hasPrefix("PlatterContainerHostingView") {
                found.append(view)
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(window)
        return found
    }

    /// Waits for `count` frames of the display to be drawn.
    static func frames(_ count: Int) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            FrameWait(count: count, done: done).start()
        }
    }

    /// The strip down the window's trailing edge (the clock, the side rail and the toolbar's buttons).
    private static func stripRect(in window: UIWindow) -> CGRect {
        let insets = window.safeAreaInsets
        let width = max(insets.left, insets.right)
        guard width >= 30 else { return .zero }
        let x = insets.right >= insets.left ? window.bounds.width - width : 0
        return CGRect(x: x, y: 0, width: width, height: window.bounds.height)
    }
}


/// The tab bar as a train between the side rail's place (or the whole width's bar) and the bottom of the left half
/// (C88). The glass and the selection's lens slide as one unit (the bar's `sublayerTransform`); each tab's icon
/// is a car (a transform on its two buttons, their clipping lifted while it runs). One progress drives it all: the
/// split's value (C97; the bar's width stops short of the whole width on the Duo's rail), or, when the Duo folds or
/// unfolds with the player open and the app's half comes or goes at once, the target itself.
/// C104 (D280 (3), D279 (1)): each car's place along its own way is a pure function of that progress
/// (`SplitCloseGeometry.carProgress`): the tabs keep their order at every frame both ways, a reversal or a drag
/// turns them round exactly where they are, none ever steps back, and each reaches its rail slot with no speed left,
/// one after the other (the landing's settle). (C88 to C103 gave each car a spring of its own after the selected
/// tab's, then held them to the glass and to one way: logged, the Library's icon ran up to 0.13 of its way behind
/// the tabs on both sides of it.) The selected tab's icon rides in the accent's colour all the way (D279 (3)).
@MainActor
final class SplitTrain: NSObject {
    static private(set) var current: SplitTrain?
    /// Left by the open's first frame for the train to move: the mini-player's picture and how far it slides.
    static var pendingMiniPicture: (view: UIView, travel: CGFloat)?

    /// The glass's spring when the app's half comes or goes at once (otherwise it moves with the app).
    static let unitDuration: Double = 0.45
    /// The longest a train waits for the bar to be laid out where it goes.
    static let waitLimit: CFTimeInterval = 1.0
    /// C100: how long a car's last bit of way into the rail takes after the hand-over (a spring with no bounce).
    static let landing: Double = 0.25
    /// C104: the glass reaches this far round a car's middle (the rail's capsule round its icons), so a car a little
    /// behind on its way to the rail is still inside it.
    static let carRoom: CGFloat = 24
    /// C103: how fast the cars' ends follow the bar's layout as it narrows on an open (a time constant, in seconds).
    static let endEase: Double = 0.05

    /// Where the bar's tabs stood at rest before the last open (the rail's slots on the Duo), kept for its close.
    /// Nil when the rail's tabs weren't found (C90: a glass sent to a made-up place flew off to a corner).
    /// `named`: the rail shows its tabs' names (C103: it does under the inner display's size classes, not on the
    /// cover display turned as it is; the cars' names then stay all the way).
    private static var rest: (window: CGSize, cars: [CGPoint], unit: CGPoint, unitSize: CGSize, lensSize: CGSize?,
                              fullWidth: CGFloat, isRail: Bool, named: Bool)?

    private struct Car {
        /// The tab's buttons: the plain icon and the tinted one.
        var views: [UIView]
        /// Its centre from the platter's (the glass's) centre, as laid out.
        var offset: CGPoint
        var start: CGPoint
        var end: CGPoint
        var q: CGFloat
        /// Where it was last drawn (the hand-over to the rail starts from there).
        var shown: CGPoint = .zero
        /// Its last drawn place on a tick and its speed then, in points a second (the hand-over carries it on).
        var lastStep: (at: CFTimeInterval, point: CGPoint)?
        var speed: CGPoint = .zero
        /// After the hand-over to the rail: what's left of its way (C100: always, however small), and the share of it
        /// still drawn, which springs from 1 to 0 with no bounce, starting at the car's own speed.
        var residual: CGPoint = .zero
        var share: CGFloat = 0
        var shareV: CGFloat = 0
    }

    private weak var tabs: UITabBarController?
    private(set) var target: CGFloat
    private var carried: Bool
    private let halfWidth: CGFloat
    private var fullWidth: CGFloat
    private var onRest: () -> Void

    private var starts: [CGPoint] = []
    private var unitStart: CGPoint?
    /// The glass's size at rest (the rail's tall capsule) and beside the player (the bar's wide one), and the
    /// selection lens's (C98: the glass morphs between them with the cars).
    private var unitStartSize: CGSize?
    private var unitEndSize: CGSize = .zero
    private var lensStartSize: CGSize?
    private var lensEndSize: CGSize = .zero
    /// The glass drawn while the train runs (`TabGlassStandIn`).
    private let standIn = TabGlassStandIn()
    private var cars: [Car] = []
    /// The glass's centre from the bar's centre (it's centred: about zero), and the bar's left edge and middle.
    private var platterOffset: CGPoint = .zero
    private var barMinX: CGFloat = 0
    private var barMidY: CGFloat = 0
    private var unitEnd: CGPoint = .zero
    private var unitQ: CGFloat = 0
    private var unitV: CGFloat = 0
    private var hasUnit = false
    /// The selected tab's car, the locomotive.
    private var selected = 0
    private weak var lens: UIView?
    private var unclipped: [UIView] = []
    private var handedOver = false
    /// A picture of each tab's icon, drawn over its car all the way, the system's own icon under it made transparent
    /// meanwhile; the selected one in the accent's colour (D279 (3)). C104 part 2: every car, not only the selected
    /// one. A car drawn by moving UIKit's own button stands where UIKit has that button laid out plus the move, and
    /// on an open's first two frames the bar's layout as it is shown isn't the one that could be read (logged once the
    /// app's frame reached into the strip: the icons 11 to 68 pt off their places for those frames, more the further
    /// along the bar). A picture stands where the train puts it, whatever the bar does under it.
    private var pictures: [Int: UIImageView] = [:]
    private var fadedIcons: [UIView] = []
    private var lastTick: CFTimeInterval = CACurrentMediaTime()
    private var since: CFTimeInterval = CACurrentMediaTime()
    private var link: CADisplayLink?
    private var watch: NSKeyValueObservation?
    /// Runs just before Core Animation commits each frame (`beforeCommit`).
    private var commitWatch: CFRunLoopObserver?
    private var miniPicture: (view: UIView, travel: CGFloat)?
    private var lastNavigation: [CGPoint] = []
    /// The close is moving the toolbar's buttons and the title along the progress (C90).
    private var followsToolbar = false
    /// When a close's progress reached 0, waiting for the rail (C97).
    private var homeSince: CFTimeInterval?
    /// C103: how small the bar was drawn as the train started (0.70 with the page scrolled down beside the player,
    /// `DuoSplitChrome.shrink`; 1 otherwise), and the glass's foot in the bar, which the shrink keeps in place. The
    /// train draws the bar that small at its start beside the player and at its full size once `growsOver` of the
    /// way to the rail, the cars, the lens and the glass with it.
    private var boardedScale: CGFloat = 1
    private var barFoot: CGFloat = 0
    static let growsOver: CGFloat = 0.35
    /// C103 (C100's follow-up, the open's last frame: Home and Search stepped 27 pt as the train ended). An open boards
    /// the bar on the first frame of its narrowing, laid out for nearly the whole width and of another kind (logged on
    /// the stand-in: 65 pt tall, its tabs 81 to 91 pt apart), while beside the player UIKit lays the tabs out 67 pt
    /// apart, closer the narrower the bar gets. So on an open the cars' ends, the glass's size and the lens's follow
    /// the bar's own layout as it narrows, and each car lands on its tab. (A close boards the bar at rest beside the
    /// player: its ends are right from the start and stay.)
    private var followsLayout = false
    private var layoutSeen: CFTimeInterval = 0
    /// C103: the tabs' names go as the cars near the rail (`labelsFrom`...`labelsTo` of a car's way) and are put
    /// back as the train ends. Only between a rail and a bar: a whole-width bar keeps its names.
    private var fadesLabels = false
    private var fadedLabels: [UIView] = []
    /// How far along its way (toward the player) the lens starts to show.
    static let lensFrom: CGFloat = 0.9
    static let labelsFrom: CGFloat = 0.3
    static let labelsTo: CGFloat = 0.8

    private init(target: CGFloat, carried: Bool, halfWidth: CGFloat, tabs: UITabBarController, onRest: @escaping () -> Void) {
        self.target = target
        self.carried = carried
        self.halfWidth = halfWidth
        self.tabs = tabs
        self.onRest = onRest
        // The bar spans the tab container, which is as wide as the app with its leading safe area.
        fullWidth = tabs.tabBar.superview.map { _ in DuoSplitChrome.tabContainerWidth(tabs) } ?? tabs.view.bounds.width
    }

    /// Starts a train toward `target` (1 beside the player, 0 the whole width), or turns the running one round.
    static func run(toward target: CGFloat, carried: Bool, halfWidth: CGFloat, tabs: UITabBarController,
                    onRest: @escaping () -> Void) {
        // (C103: but not one that has handed over to the rail and is landing: an open then starts afresh.)
        if let current, current.handedOver, target > 0.5 { current.stop() }
        if let current {
            current.target = target
            current.carried = carried
            current.onRest = onRest
            current.since = CACurrentMediaTime()
            current.homeSince = nil
            if let picture = pendingMiniPicture {
                current.miniPicture?.view.removeFromSuperview()
                current.miniPicture = picture
                pendingMiniPicture = nil
            }
            return
        }
        let train = SplitTrain(target: target, carried: carried, halfWidth: halfWidth, tabs: tabs, onRest: onRest)
        train.miniPicture = pendingMiniPicture
        pendingMiniPicture = nil
        current = train
        train.begin()
    }

    private func begin() {
        guard let tabs, let window = tabs.view.window else { return finish() }
        let space: UIView = tabs.view
        let bar = tabs.tabBar
        boardedScale = DuoSplitChrome.handShrinkToTrain(bar)
        let progress: CGFloat = target > 0.5 ? 0 : 1
        if target > 0.5, !carried {
            // The open: the tabs stand at rest (the rail, or the whole width's bar); they leave from there.
            // C90: on the Duo the rail's tabs aren't in the bar (`railCars`); the bar's own tabs elsewhere.
            let isRail = Self.isRail(bar)
            let found = isRail ? Self.railCars(in: tabs) : Self.tabCars(in: bar, space: space)
            starts = found.map { views in
                let centre = isRail ? Self.railCentre(views[0], in: space) : Self.layoutCentre(views[0], in: space)
                let icon = Self.iconOffset(in: views[0])
                return CGPoint(x: centre.x + icon.x, y: centre.y + icon.y)
            }
            if let platter = found.first.flatMap({ Self.platter(of: $0[0]) }) {
                unitStart = isRail ? Self.railCentre(platter, in: space) : Self.layoutCentre(platter, in: space)
                unitStartSize = platter.bounds.size
                lensStartSize = Self.lens(in: platter)?.bounds.size
            }
            let named = found.contains { Self.showsName($0[0]) }
            Self.rest = unitStart.map { (window.bounds.size, starts, $0, unitStartSize ?? .zero, lensStartSize, fullWidth, Self.isRail(bar), named) }
        } else if !carried, let rest = Self.rest, rest.window == window.bounds.size {
            // The close: back to the rail's slots they left from. (Not to a whole width bar's: it spreads its tabs
            // out only once the mini-player is back, after the train; they go to where the bar lays them out.)
            if rest.isRail {
                starts = rest.cars
                unitStart = rest.unit
                unitStartSize = rest.unitSize
                lensStartSize = rest.lensSize
            }
            fullWidth = rest.fullWidth
        } else if !carried {
            fullWidth = max(window.bounds.width - window.safeAreaInsets.right, halfWidth + 1)
        }
        for car in cars.indices { cars[car].q = progress }
        unitQ = progress
        watch = bar.layer.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            ifOnMainThread { self?.update(advance: false) }
        }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.runsAtFullRate()
        link.add(to: .main, forMode: .common)
        self.link = link
        // C98: drawn once more after the frame's layout, just before Core Animation commits it (its own observer
        // runs at 2,000,000). The tick and the bar's size come before SwiftUI and UIKit have laid the page out at the
        // frame's width; what's drawn as a move from the laid-out place (the cars, the toolbar's buttons, the
        // title) then went with the new layout while what's drawn at a place of its own (the glass) didn't: the
        // buttons stood a frame's travel (up to 80 pt on the simulator) out of their glass.
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.beforeCommit() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        commitWatch = observer
        update(advance: false)
    }

    /// The toolbar's glass capsule whose layout is watched (`watchToolbar`).
    private weak var watchedCapsule: UIView?
    private var capsuleWatch: NSKeyValueObservation?
    private var isRedrawing = false

    /// C98: SwiftUI lays the half's navigation bar out during Core Animation's commit, after anything that runs
    /// before it (logged: the capsule 76 pt on from where the frame was drawn). Watching the capsule's place, the
    /// buttons and their glass are drawn again as it's laid out, so what's committed matches.
    func watchToolbar(_ capsule: UIView?) {
        guard capsule !== watchedCapsule else { return }
        capsuleWatch?.invalidate()
        capsuleWatch = nil
        watchedCapsule = capsule
        guard let capsule else { return }
        capsuleWatch = capsule.layer.observe(\.position, options: [.new]) { [weak self] _, _ in
            ifOnMainThread { self?.redraw() }
        }
    }

    private func redraw() {
        guard !isRedrawing, Self.current === self else { return }
        isRedrawing = true
        update(advance: false)
        isRedrawing = false
    }

    /// The frame's layout done (laid out now if it's pending), everything is drawn against it.
    private func beforeCommit() {
        guard Self.current === self, let window = tabs?.view.window else { return }
        window.layoutIfNeeded()
        update(advance: false)
    }

    @objc private func tick(_ link: CADisplayLink) {
        update(advance: true)
    }

    /// The progress the cars follow: the split's own value (`PlayerOpening.splitProgress`, the spring's or the
    /// finger's), or, carried across a fold, the target. C97: it was read from the bar's width, which stops short of
    /// the whole width (filmed and logged on the Duo's rail: the bar grows only to the app's width less the strip,
    /// 594 of 678 pt), so the train, the toolbar's buttons and the title stood still a quarter of the way from home
    /// for the close's last 0.35 s and jumped there when the bar became the rail.
    private func master(bar: UITabBar) -> CGFloat {
        if carried { return target }
        if Self.isRail(bar) { return 0 }
        return min(max(DuoSplitChrome.lastProgress, 0), 1)
    }

    /// C98: never inside an animation of UIKit's or SwiftUI's (the bar's size is observed inside the layout of a
    /// SwiftUI animation, which UIKit animates with it): each car's, button's and glass's frame is drawn as it's
    /// set, with no animation of its own lagging behind the others.
    private func update(advance: Bool) {
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            drawFrame(advance: advance)
            CATransaction.commit()
        }
    }

    private func drawFrame(advance: Bool) {
        guard let tabs, tabs.view.window != nil else { return finish() }
        let space: UIView = tabs.view
        let bar = tabs.tabBar
        let now = CACurrentMediaTime()
        let isRail = Self.isRail(bar)
        // Carried across a fold: the app's half went at once (nothing to slide out of), or never came.
        if carried, target < 0.5, cars.isEmpty || isRail || abs(bar.bounds.width - halfWidth) > 2 {
            return finish()
        }
        if cars.isEmpty, !handedOver {
            // C99: the title rides from the first drawing (the open's first frames showed it at its new size).
            if !carried, !isRail { DuoSplitChrome.followTitle(master: master(bar: bar)) }
            let laidOutBeside = !isRail && (carried ? abs(bar.bounds.width - halfWidth) <= 2 : bar.bounds.width < fullWidth - 0.5 || target < 0.5)
            if laidOutBeside { board(bar: bar, space: space) }
            if cars.isEmpty {
                if now - since > Self.waitLimit { finish() }
                return
            }
        }
        if !handedOver, isRail, target < 0.5 { handOver(bar: bar, space: space) }
        let m = master(bar: bar)
        if advance, handedOver {
            // After the hand-over each car's last bit of way into its rail slot springs out from its own speed.
            let dt = min(now - lastTick, 1.0 / 30)
            for index in landers.indices where landers[index].share > 0 {
                var share = landers[index].share, v = landers[index].shareV
                Self.spring(&share, &v, to: 0, dt: dt, duration: Self.landing, bounce: 0)
                if share <= 0.002 { share = 0; v = 0 }
                landers[index].share = share
                landers[index].shareV = v
            }
        }
        if advance {
            let dt = min(now - lastTick, 1.0 / 30)
            lastTick = now
            if carried { Self.spring(&unitQ, &unitV, to: m, dt: dt, duration: Self.unitDuration, bounce: 0) }
        }
        if !carried {
            unitQ = m
            SplitMiniReturn.shared.follow(master: m, closing: target < 0.5)
        }
        // C104: every car's place on its way from the glass's, in their order (`SplitCloseGeometry.carProgress`).
        if !handedOver {
            for index in cars.indices { cars[index].q = SplitCloseGeometry.carProgress(unitQ, index: index, count: cars.count) }
        }
        place(bar: bar, master: m, tick: advance ? now : nil)
        if !handedOver, !carried {
            // C90: the buttons and the title ride back to the strip along the progress (and out again if the
            // close is taken back); C98: the open rides them out the same way. Without the open's record, they fly
            // home at the end as before.
            if DuoSplitChrome.followToolbar(master: m) {
                followsToolbar = true
            } else {
                let shown = DuoSplitChrome.navigationButtonCentres()
                if !shown.isEmpty { lastNavigation = shown }
            }
        }
        if advance, isAtRest(master: m, now: now, bar: bar) { finish() }
    }

    /// The bar is laid out beside the player: its tabs become the cars, each knowing where it goes.
    private func board(bar: UITabBar, space: UIView) {
        // Called as the bar takes its new size, before UIKit has laid its insides out (or moved its centre): lay
        // them out now, and measure them from the bar's own bounds. The bar starts at the container's leading edge.
        bar.layoutIfNeeded()
        let found = Self.tabCars(in: bar, space: bar)
        guard let first = found.first, let platter = Self.platter(of: first[0]) else { return }
        barMinX = 0
        barMidY = Self.layoutCentre(bar, in: space).y
        let inBar = Self.layoutCentre(platter, in: bar)
        platterOffset = CGPoint(x: inBar.x - bar.bounds.midX, y: inBar.y - bar.bounds.midY)
        let platterCentre = CGPoint(x: bar.bounds.width / 2 + platterOffset.x, y: barMidY + platterOffset.y)
        unitEnd = CGPoint(x: barMinX + halfWidth / 2 + platterOffset.x, y: barMidY + platterOffset.y)
        let progress: CGFloat = target > 0.5 ? 0 : 1
        // Carried in (or out): from (to) just past the hinge, under the player.
        let travel = halfWidth - (unitEnd.x - platter.bounds.width / 2) + 12
        unitEndSize = platter.bounds.size
        if carried {
            unitStart = CGPoint(x: unitEnd.x + travel, y: unitEnd.y)
            unitStartSize = unitEndSize
        }
        hasUnit = unitStart != nil
        cars = found.enumerated().map { index, views in
            // C103: a car is its tab's icon (see `iconOffset`), so its offset in the glass is the icon's.
            let centre = Self.layoutCentre(views[0], in: platter)
            let icon = Self.iconOffset(in: views[0])
            let offset = CGPoint(x: centre.x + icon.x - platter.bounds.midX, y: centre.y + icon.y - platter.bounds.midY)
            let end = CGPoint(x: unitEnd.x + offset.x, y: unitEnd.y + offset.y)
            let start: CGPoint
            if carried {
                start = CGPoint(x: end.x + travel, y: end.y)
            } else if index < starts.count {
                start = starts[index]
            } else {
                // No slot of its own at rest: from where the whole width's bar would have it.
                start = CGPoint(x: end.x + (fullWidth - halfWidth) / 2, y: end.y)
            }
            return Car(views: views, offset: offset, start: start, end: end, q: progress)
        }
        unclip(cars.flatMap(\.views))
        if let tabs, tabs.selectedIndex != NSNotFound, tabs.selectedIndex < cars.count { selected = tabs.selectedIndex }
        lens = Self.lens(in: platter)
        lensEndSize = lens?.bounds.size ?? .zero
        barFoot = found.flatMap { $0 }.map { Self.layoutCentre($0, in: bar).y + $0.bounds.height / 2 }.max() ?? bar.bounds.height
        followsLayout = !carried && abs(bar.bounds.width - halfWidth) > 2
        layoutSeen = CACurrentMediaTime()
        fadesLabels = !carried && unitStart != nil && Self.rest?.isRail == true && Self.rest?.named == false
    }

    /// A tab button's names drawn at `alpha` (kept to put back).
    private func fade(labelsIn view: UIView, to alpha: CGFloat) {
        func visit(_ view: UIView) {
            if view is UILabel {
                if view.alpha != alpha { view.alpha = alpha }
                if !fadedLabels.contains(where: { $0 === view }) { fadedLabels.append(view) }
                return
            }
            view.subviews.forEach(visit)
        }
        visit(view)
    }

    private func showLabels() {
        for view in fadedLabels { view.alpha = 1 }
        fadedLabels = []
    }


    /// C103: one drawing of an open: the ends beside the player are taken from the bar as UIKit has it laid out now,
    /// eased over a few frames (its kind changes once early on, a step), and exactly once the split is there.
    private func followLayout(bar: UITabBar, platter: UIView, found: [[UIView]], master: CGFloat) {
        let now = CACurrentMediaTime()
        let share: CGFloat = master >= 0.999 ? 1 : CGFloat(1 - exp(-min(max(now - layoutSeen, 0), 0.1) / Self.endEase))
        layoutSeen = now
        func ease(_ value: inout CGFloat, to goal: CGFloat) {
            value = abs(goal - value) < 0.25 ? goal : value + (goal - value) * share
        }
        let inBar = Self.layoutCentre(platter, in: bar)
        ease(&platterOffset.x, to: inBar.x - bar.bounds.midX)
        ease(&platterOffset.y, to: inBar.y - bar.bounds.midY)
        unitEnd = CGPoint(x: barMinX + halfWidth / 2 + platterOffset.x, y: barMidY + platterOffset.y)
        ease(&unitEndSize.width, to: platter.bounds.width)
        ease(&unitEndSize.height, to: platter.bounds.height)
        // (The bar's change of kind makes its glass anew, and the lens in it.)
        if let current = Self.lens(in: platter), current !== lens {
            lens?.transform = .identity
            lens?.alpha = 1
            lens = current
        }
        for index in cars.indices {
            guard let first = found[index].first else { continue }
            let centre = Self.layoutCentre(first, in: platter)
            let icon = Self.iconOffset(in: first)
            ease(&cars[index].offset.x, to: centre.x + icon.x - platter.bounds.midX)
            ease(&cars[index].offset.y, to: centre.y + icon.y - platter.bounds.midY)
            cars[index].end = CGPoint(x: unitEnd.x + cars[index].offset.x, y: unitEnd.y + cars[index].offset.y)
        }
    }

    /// The close's last frame on the Duo: the bar is the rail again. Each car carries on from where it was drawn
    /// into its slot in the rail; the rail's glass stands at once.
    private func handOver(bar: UITabBar, space: UIView) {
        handedOver = true
        handedOverAt = CACurrentMediaTime()
        // The strip's own buttons and title stand where the followed ones arrived.
        if followsToolbar { DuoSplitChrome.endToolbarFollow(closed: true) }
        // C103: the cars' pictures first (below), then the cars themselves are let go.
        land(in: space)
        hasUnit = false
        bar.layer.sublayerTransform = CATransform3DIdentity
        lens?.transform = .identity
        for car in cars { for view in car.views { view.transform = .identity } }
        showLabels()
        lens?.alpha = 1
        cars = []
    }

    /// C103: the rail's own draw-in. On the frame the bar becomes the rail its tabs aren't there yet (logged on the
    /// stand-in: none found), and the rail then fades in, glass and icons, over the next frames. The train ended
    /// there, so for those frames nothing solid stood in the rail's place: filmed, the icons and their glass
    /// blinked pale as the close ended, what was left of the tabs\' small skip once the icons
    /// arrived on their slots. Now a picture of each car's icon carries on from where it was drawn into its slot
    /// (C100's landing, at its own speed), over the train's glass, and both stay until the rail's own stands
    /// solid under them (or `railWait` at most).
    private struct Lander {
        let view: UIImageView
        let slot: CGPoint
        var residual: CGPoint
        var share: CGFloat
        var shareV: CGFloat
    }

    private var landers: [Lander] = []
    private var handedOverAt: CFTimeInterval = 0
    static let railWait: CFTimeInterval = 0.6

    private func land(in space: UIView) {
        for (index, car) in cars.enumerated() where index < starts.count {
            guard let button = car.views.first, let icon = Self.icon(in: button), let image = icon.image else { continue }
            let copy = UIImageView(image: image)
            copy.preferredSymbolConfiguration = icon.preferredSymbolConfiguration
            copy.contentMode = icon.contentMode
            // (The bar draws its plain icons in the label's colour whatever their tint: so are these.) The selected
            // one in the accent's, as it rode (D279 (3)).
            // C104 (D280 (1), the owner: closing split view flashes the default purple before the chosen red): it took
            // the plain icon's own `tintColor`, which is UIKit's default accent, not the app's (filmed with Red chosen:
            // the rail's selected icon purple for 0.2 s as the close ended).
            copy.tintColor = index == selected ? Self.accent : .label
            copy.bounds = CGRect(origin: .zero, size: icon.bounds.size)
            copy.isUserInteractionEnabled = false
            copy.center = car.shown
            space.addSubview(copy)
            let slot = starts[index]
            let residual = CGPoint(x: car.shown.x - slot.x, y: car.shown.y - slot.y)
            let (share, speed) = SplitCloseGeometry.landing(residual: residual, speed: car.speed)
            landers.append(Lander(view: copy, slot: slot, residual: residual, share: share, shareV: speed))
        }
        endSelectedRide()
    }

    /// The accent the app's own pictures of a selected tab are drawn in: the one chosen in Settings.
    private static var accent: UIColor { UIColor(AppearanceModel.shared.accent.color) }

    /// D279 (3): the selected tab's icon rides in the accent's colour. The system draws the tinted icon only through
    /// the selection's lens where UIKit laid it out, so on the way the tab showed plain and took its colour at each
    /// end. A picture of it in the accent rides over its car instead (the plain one under it out of sight), from the
    /// rail's own tinted icon to the lens's beside the player and back. C104 part 2: the other tabs' icons ride as
    /// pictures too, in the label's colour as the bar draws them.
    private func ride(_ index: Int, _ button: UIView, at point: CGPoint, scale: CGFloat) {
        guard let space = tabs?.view, let icon = Self.icon(in: button), let image = icon.image else { return }
        let picture: UIImageView
        if let made = pictures[index] {
            picture = made
        } else {
            picture = UIImageView(image: image)
            picture.preferredSymbolConfiguration = icon.preferredSymbolConfiguration
            picture.contentMode = icon.contentMode
            picture.isUserInteractionEnabled = false
            space.addSubview(picture)
            pictures[index] = picture
        }
        if picture.image !== image { picture.image = image }
        let tint: UIColor = index == selected ? Self.accent : .label
        if picture.tintColor != tint { picture.tintColor = tint }
        picture.bounds = CGRect(origin: .zero, size: icon.bounds.size)
        picture.center = point
        picture.transform = scale < 1 ? CGAffineTransform(scaleX: scale, y: scale) : .identity
        // Every picture the button draws its icon with (filmed: with only the first made transparent, a second showed
        // beside the riding picture on the frames the bar's layout was off).
        func fade(_ view: UIView) {
            if view is UIImageView {
                if view.alpha != 0 {
                    view.alpha = 0
                    if !fadedIcons.contains(where: { $0 === view }) { fadedIcons.append(view) }
                }
                return
            }
            view.subviews.forEach(fade)
        }
        // (Both of the tab's buttons, the plain one and the tinted one: which of them is drawn isn't the first found.)
        if index < cars.count { cars[index].views.forEach(fade) } else { fade(button) }
    }

    private func endSelectedRide() {
        for picture in pictures.values { picture.removeFromSuperview() }
        pictures = [:]
        for view in fadedIcons { view.alpha = 1 }
        fadedIcons = []
    }

    /// Where the cars' pictures are drawn now, in the window, in the tabs' order (for the debug log: the icons seen
    /// are these while a train runs); nil with none.
    func ridingCentres() -> [CGPoint]? {
        guard !pictures.isEmpty, let space = tabs?.view else { return nil }
        return pictures.keys.sorted().compactMap { index in
            pictures[index].map { space.convert(($0.layer.presentation() ?? $0.layer).position, to: nil) }
        }
    }

    /// The rail's own tabs are there and drawn at full strength.
    private func railIsSolid() -> Bool {
        guard let tabs, let first = Self.railCars(in: tabs).first?.first else { return false }
        var opacity: Float = 1
        var view: UIView? = first
        while let current = view, current !== tabs.view {
            opacity *= current.layer.presentation()?.opacity ?? current.layer.opacity
            view = current.superview
        }
        return opacity > 0.98
    }

    /// The glass drawn while the train runs (`TabGlassStandIn`) at `q` of the way from the rail's capsule to the bar's.
    private func glassRect(q: CGFloat) -> CGRect? {
        guard let unitStart, let from = unitStartSize, from.width > 1, unitEndSize.width > 1, !cars.isEmpty || handedOver else { return nil }
        let centre = Self.lerp(unitStart, unitEnd, q)
        let size = CGSize(width: from.width + (unitEndSize.width - from.width) * q, height: from.height + (unitEndSize.height - from.height) * q)
        return CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Draws the glass and every car where the progress puts them, against the bar as UIKit has laid it out now.
    private func place(bar: UITabBar, master: CGFloat, tick: CFTimeInterval?) {
        // Measured afresh each time, inside the bar (laid out now if UIKit hasn't yet in this pass): the glass
        // changes its layout near the whole width (its tabs spread out).
        bar.layoutIfNeeded()
        // C104 part 2: and with none of UIKit's own animations of that layout left running under the cars (near the
        // whole width the bar re-lays its tabs out as it narrows, animated: what was shown wasn't what could be read).
        if !handedOver { Self.settle(bar.layer) }
        // After the hand-over the cars are the rail's, outside the bar (C90): measured in the controller's view.
        let found = handedOver ? tabs.map(Self.railCars(in:)) ?? [] : Self.tabCars(in: bar, space: bar)
        // C100: the bar where UIKit has it now. Logged per frame: over the close's last 6 % the bar grew taller at its
        // foot (the accessory's room), so a place worked out from its middle as the train boarded put every car 9 pt
        // below where it was meant to be, and the hand-over took that back in one frame. (A bar's centre read during
        // its size change is a frame old, but the drawing just before the commit, after the layout, has it right.)
        let origin: CGPoint
        if let space = tabs?.view {
            let centre = Self.layoutCentre(bar, in: space)
            // C103: across, the bar stands at the leading edge of the tabs' own holder (as `board` takes it for the
            // ends). On the frame its kind changes, the two views between the bar and that holder aren't laid out
            // yet when the train first draws (logged: both still centred on the window, half the strip off), and
            // that drawing is the one shown: every icon stood 44 pt left of the rail's on an open's first frame.
            var holder: UIView = bar
            while let above = holder.superview, above !== space { holder = above }
            let holderMinX = holder === bar ? centre.x - bar.bounds.width / 2 : holder.center.x - holder.bounds.width / 2
            let x = Self.isRail(bar) ? centre.x - bar.bounds.width / 2 : holderMinX + barMinX
            origin = CGPoint(x: x, y: centre.y - bar.bounds.height / 2)
        } else {
            origin = CGPoint(x: barMinX, y: barMidY - bar.bounds.height / 2)
        }
        // The ends beside the player go with the bar too (the open's cars otherwise landed 9.5 pt off and stepped there
        // as the train ended).
        let liveMidY = origin.y + bar.bounds.height / 2
        if !handedOver, !Self.isRail(bar), abs(liveMidY - barMidY) > 0.01 {
            let dy = liveMidY - barMidY
            barMidY = liveMidY
            unitEnd.y += dy
            if carried { unitStart?.y += dy }
            for index in cars.indices {
                cars[index].end.y += dy
                if carried { cars[index].start.y += dy }
            }
        }
        func laidOut(_ view: UIView) -> CGPoint {
            if handedOver, let space = tabs?.view { return Self.railCentre(view, in: space) }
            let local = Self.layoutCentre(view, in: bar)
            return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
        }
        // UIKit may have made the buttons anew: the cars take the ones there now.
        if found.count == cars.count {
            for index in cars.indices where cars[index].views.first !== found[index].first {
                for view in cars[index].views { view.transform = .identity }
                cars[index].views = found[index]
                for view in fadedIcons { view.alpha = 1 }
                fadedIcons = []
            }
            unclip(found.flatMap { $0 })
        }
        let platter = found.first.flatMap { Self.platter(of: $0[0]) }
        if followsLayout, target > 0.5, !handedOver, !Self.isRail(bar), found.count == cars.count, let platter {
            followLayout(bar: bar, platter: platter, found: found, master: master)
        }
        var unitShift = CGPoint.zero
        if hasUnit, !handedOver, let unitStart, let platter {
            let at = Self.lerp(unitStart, unitEnd, unitQ)
            let now = laidOut(platter)
            unitShift = CGPoint(x: at.x - now.x, y: at.y - now.y)
        }
        // C103: scaled about the bar's middle with its foot kept, as the shrink draws it at rest; the cars' and the
        // lens's moves are inside it, the glass beside it is put the same way below.
        let scale = shrinkScale(master: master)
        let drop = scale < 1 ? TabBarShrinkRule.drop(scale: scale, height: bar.bounds.height, foot: barFoot) : 0
        bar.layer.sublayerTransform = scale < 1
            ? CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1), CATransform3DMakeTranslation(unitShift.x, unitShift.y + drop, 0))
            : CATransform3DMakeTranslation(unitShift.x, unitShift.y, 0)
        var glass = glassRect(q: handedOver ? 0 : unitQ)
        // C104: the glass holds every car: one a little behind on its way (the train's order) stretches it that far,
        // so no icon ever rides outside its glass (C100 pushed the cars back inside, which broke their order).
        if !handedOver, let nominal = glass {
            var held = nominal
            for (index, car) in cars.enumerated() {
                let at = Self.lerp(car.start, car.end, SplitCloseGeometry.carProgress(unitQ, index: index, count: cars.count))
                held = held.union(CGRect(x: at.x - Self.carRoom, y: at.y - Self.carRoom, width: 2 * Self.carRoom, height: 2 * Self.carRoom))
            }
            glass = held
        }
        // What the bar draws is scaled about its middle and dropped (the shrink): so is what's drawn beside it.
        let middle = CGPoint(x: origin.x + bar.bounds.width / 2 + unitShift.x, y: origin.y + bar.bounds.height / 2 + unitShift.y)
        func drawn(_ point: CGPoint) -> CGPoint {
            scale < 1 ? CGPoint(x: middle.x + (point.x - middle.x) * scale, y: middle.y + (point.y - middle.y) * scale + drop) : point
        }
        if scale < 1, let whole = glass {
            let corner = drawn(whole.origin)
            glass = CGRect(x: corner.x, y: corner.y, width: whole.width * scale, height: whole.height * scale)
        }
        for index in cars.indices {
            let car = cars[index]
            guard let first = car.views.first else { continue }
            // C103: the car is the tab's icon, where UIKit has it now (`iconOffset`).
            let button = laidOut(first)
            let icon = Self.iconOffset(in: first)
            let base = CGPoint(x: button.x + icon.x, y: button.y + icon.y)
            let shown: CGPoint
            if handedOver {
                shown = CGPoint(x: base.x + car.residual.x * car.share, y: base.y + car.residual.y * car.share)
            } else {
                shown = Self.lerp(car.start, car.end, car.q)
            }
            if let tick {
                if let last = car.lastStep, tick - last.at > 0.001 {
                    cars[index].speed = CGPoint(x: (shown.x - last.point.x) / (tick - last.at), y: (shown.y - last.point.y) / (tick - last.at))
                }
                cars[index].lastStep = (tick, shown)
            }
            cars[index].shown = shown
            let move = CGAffineTransform(translationX: shown.x - base.x - unitShift.x, y: shown.y - base.y - unitShift.y)
            for view in car.views { view.transform = move }
            // C103: between the rail and the bar the tabs' names come and go with the way (the rail has none): gone by
            // the time a car is near the rail, so nothing vanishes as the rail takes over, or shows at once as it's left.
            if fadesLabels, !handedOver {
                let alpha = NowPlayingMorph.ramp(min(max(car.q, 0), 1), from: Self.labelsFrom, to: Self.labelsTo)
                for view in car.views { fade(labelsIn: view, to: alpha) }
            }
            // The selection's lens. C88 kept it over the locomotive; filmed for C103 with the car at its icon's
            // place, the lens moved off its own place draws as a grey square over the icon and shows neither icon
            // in it (the tinted one is drawn only where UIKit laid the lens out). So on the way the lens rides with
            // the icon but out of sight, there only in the way's last tenth beside the player; the selected icon
            // travels plain, as it did, and takes its colour at each end.
            if index == selected, !handedOver, let lens {
                Self.settle(lens.layer)
                lens.transform = move
                lens.alpha = NowPlayingMorph.ramp(min(max(car.q, 0), 1), from: Self.lensFrom, to: 1)
            }
            // Each icon's picture rides at the car's place; the selected one in the accent's colour (D279 (3)).
            if !handedOver { ride(index, first, at: drawn(shown), scale: scale) }
        }
        for lander in landers {
            lander.view.center = CGPoint(x: lander.slot.x + lander.residual.x * lander.share, y: lander.slot.y + lander.residual.y * lander.share)
        }
        // C98 (the glass behind the tabs went wrong): the bar's
        // glass isn't in the bar (a `_GlassGroupView` beside it matches the platter's layout, not the train's move),
        // so it stood where UIKit laid the bar out, and kept the bar's wide shape into the rail. While the train runs
        // the system's glass is hidden and a glass of the system's own kind is drawn at the train's place, its shape
        // going between the rail's capsule and the bar's with the progress.
        if let glass, let tabs {
            standIn.draw(glass, in: tabs.view, bar: bar)
        }
        if let miniPicture {
            // Toward the incoming page, with the app's narrowing.
            miniPicture.view.transform = CGAffineTransform(translationX: miniPicture.travel * master, y: 0)
            if master > 0.98 || carried {
                miniPicture.view.removeFromSuperview()
                self.miniPicture = nil
            }
        }
    }

    /// How small the bar is drawn at `master` (1 beside the player): the size it boarded at there, its full size
    /// from `growsOver` of the way on, eased; so a close taken back shrinks it again.
    private func shrinkScale(master: CGFloat) -> CGFloat {
        guard boardedScale < 1, !carried, !handedOver else { return 1 }
        let way = min(max((1 - master) / Self.growsOver, 0), 1)
        return boardedScale + (1 - boardedScale) * way * way * (3 - 2 * way)
    }

    private func isAtRest(master: CGFloat, now: CFTimeInterval, bar: UITabBar) -> Bool {
        // C103: landing in the rail, until its own tabs stand solid under the pictures.
        if handedOver {
            return (landers.allSatisfy { $0.share == 0 } && railIsSolid()) || now - handedOverAt > Self.railWait
        }
        // (The cars are where the glass's progress puts them: only a carried glass has a spring of its own to end.)
        let settled = !carried || (abs(unitQ - master) < 0.002 && abs(unitV) < 0.02)
        guard settled else { return now - since > 4 }
        // C97: a close back to the rail ends with the hand-over, once UIKit has made the bar the rail (a few frames
        // after the app has its whole width); ended before, the bar's own glass and labelled tabs stood at its foot
        // for those frames. At most `waitLimit` after the split reached 0.
        if target < 0.5, !carried, !handedOver, Self.rest?.isRail == true, master < 0.002 {
            if homeSince == nil { homeSince = now }
            return now - (homeSince ?? now) > Self.waitLimit
        }
        // Only at an end: a drag held mid-way keeps the train ready.
        if abs(master - target) < 0.002 { return true }
        return master < 0.002 || master > 0.998 ? now - since > 0.3 : false
    }

    /// Ends the train at once: everything at its place, the clipping back.
    func stop() {
        link?.invalidate()
        link = nil
        if let commitWatch { CFRunLoopObserverInvalidate(commitWatch) }
        commitWatch = nil
        watch?.invalidate()
        watch = nil
        if let bar = tabs?.tabBar { bar.layer.sublayerTransform = CATransform3DIdentity }
        lens?.transform = .identity
        standIn.remove()
        for car in cars { for view in car.views { view.transform = .identity } }
        for lander in landers { lander.view.removeFromSuperview() }
        landers = []
        endSelectedRide()
        showLabels()
        lens?.alpha = 1
        for view in unclipped { view.clipsToBounds = true }
        unclipped = []
        cars = []
        if followsToolbar {
            DuoSplitChrome.endToolbarFollow(closed: target < 0.5 && !carried)
            followsToolbar = false
        } else {
            SplitTitleRide.shared.end(holdAt: nil)
        }
        miniPicture?.view.removeFromSuperview()
        miniPicture = nil
        if Self.current === self { Self.current = nil }
    }

    private func finish() {
        let ended = target < 0.5 && !carried
        let rest = onRest
        let toolbar = lastNavigation
        let followed = followsToolbar
        stop()
        if ended, !followed { DuoSplitChrome.toolbarHome(from: toolbar) }
        rest()
    }

    /// The cars ride outside the glass while they travel: the icons' clipping is lifted until the train stops.
    private func unclip(_ views: [UIView]) {
        for view in views {
            guard let holder = view.superview, holder.clipsToBounds,
                  String(describing: type(of: holder)) == "ContentView" else { continue }
            holder.clipsToBounds = false
            unclipped.append(holder)
        }
    }

    // MARK: Finding and measuring

    /// The bar's tabs in order (down a rail, across a bar), each as its buttons (the plain icon and the tinted one
    /// share a place). Hidden ones (the bar's unused Search circle) are left out.
    static func tabCars(in bar: UITabBar, space: UIView) -> [[UIView]] {
        var buttons: [UIView] = []
        func visit(_ view: UIView) {
            guard !view.isHidden else { return }
            if view is UIControl, String(describing: type(of: view)) == "_UITabButton" {
                buttons.append(view)
                return
            }
            view.subviews.forEach(visit)
        }
        visit(bar)
        let isRail = isRail(bar)
        var groups: [(at: CGPoint, views: [UIView])] = []
        for button in buttons {
            let at = layoutCentre(button, in: space)
            if let index = groups.firstIndex(where: { abs($0.at.x - at.x) < 2 && abs($0.at.y - at.y) < 2 }) {
                groups[index].views.append(button)
            } else {
                groups.append((at, [button]))
            }
        }
        return groups.sorted { isRail ? $0.at.y < $1.at.y : $0.at.x < $1.at.x }.map(\.views)
    }

    /// The side rail's tabs, top to bottom, each as its buttons (C90). On the Duo's inner display (iOS 27.2) they
    /// aren't in the `UITabBar` (C88 measured a turned phone, whose bar is at the foot) but in the floating bar's
    /// expansion platter under the tab container; told apart from the toolbar's by kind, and by standing in the
    /// strip.
    static func railCars(in tabs: UITabBarController) -> [[UIView]] {
        guard let window = tabs.view.window else { return [] }
        let space: UIView = tabs.view
        let bar = tabs.tabBar
        var groups: [(at: CGPoint, views: [UIView])] = []
        func visit(_ view: UIView) {
            guard !view.isHidden, view !== bar else { return }
            if view is UIControl, String(describing: type(of: view)) == "_UITabButton" {
                // (The window's own safe area doesn't hold the strip on the inner display: told by the half.)
                let at = railCentre(view, in: space)
                guard at.x > window.bounds.width / 2 else { return }
                if let index = groups.firstIndex(where: { abs($0.at.x - at.x) < 2 && abs($0.at.y - at.y) < 2 }) {
                    groups[index].views.append(view)
                } else {
                    groups.append((at, [view]))
                }
                return
            }
            view.subviews.forEach(visit)
        }
        visit(space)
        return groups.sorted { $0.at.y < $1.at.y }.map(\.views)
    }

    /// A rail button's centre in `space` as its holders place it (their transforms counted, its own left out: the
    /// train's own move is on the button).
    static func railCentre(_ view: UIView, in space: UIView) -> CGPoint {
        view.superview.map { $0.convert(view.center, to: space) } ?? view.center
    }

    /// The rail's top tab's frame in the window, as its holders place it.
    static func railTop(in tabs: UITabBarController) -> CGRect? {
        guard let window = tabs.view.window, let top = railCars(in: tabs).first?.first, let holder = top.superview else { return nil }
        let centre = holder.convert(top.center, to: window)
        return CGRect(x: centre.x - top.bounds.width / 2, y: centre.y - top.bounds.height / 2, width: top.bounds.width, height: top.bounds.height)
    }

    /// Ends a layer's animations and its sublayers', leaving them where they're going. Not the ones that tie a layer to
    /// another for good (`isTie`).
    static func settle(_ layer: CALayer) {
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key), !isTie(animation) else { continue }
            layer.removeAnimation(forKey: key)
        }
        layer.sublayers?.forEach(settle)
    }

    /// N105: whether an animation is one of UIKit's standing ties, which keep a layer on another one and never end (iOS
    /// 27.2: `CAMatchMoveAnimation`, and its kin for sizes and corners). The bar cuts the plain icon out under the
    /// selection's lens with one ("_UILiquidLensView.punchout.matchPosition"), set once: removed with the rest at an open,
    /// the cut stayed on the tab selected then, whose button was gone once another tab was selected, and the newly
    /// selected icon was drawn twice.
    static func isTie(_ animation: CAAnimation) -> Bool {
        String(describing: type(of: animation)).hasPrefix("CAMatch")
    }

    /// The selection's lens in a tab bar's glass.
    static func lens(in platter: UIView) -> UIView? {
        platter.subviews.first { String(describing: type(of: $0)).contains("LiquidLens") }
    }

    /// The glass holding a tab's button.
    static func platter(of button: UIView) -> UIView? {
        var view = button.superview
        while let current = view, !String(describing: type(of: current)).contains("PlatterView") { view = current.superview }
        return view
    }

    /// A view's centre in `space` (the tab bar controller's view, whose leading edge stays put) as laid out, every
    /// transform left out (the train's own included).
    static func layoutCentre(_ view: UIView, in space: UIView) -> CGPoint {
        var point = view.center
        var parent = view.superview
        while let current = parent, current !== space {
            point.x += current.center.x - current.bounds.width / 2 - current.bounds.origin.x
            point.y += current.center.y - current.bounds.height / 2 - current.bounds.origin.y
            parent = current.superview
        }
        return point
    }

    static func isRail(_ bar: UITabBar) -> Bool {
        bar.bounds.height > bar.bounds.width
    }

    /// Whether a tab button shows its name (a label with text, laid out and not made transparent).
    static func showsName(_ button: UIView) -> Bool {
        var shows = false
        func visit(_ view: UIView) {
            guard !shows, !view.isHidden, view.alpha > 0.01 else { return }
            if let label = view as? UILabel {
                shows = label.bounds.width > 1 && !(label.text ?? "").isEmpty
                return
            }
            view.subviews.forEach(visit)
        }
        visit(button)
        return shows
    }

    /// C103: a tab button's icon, from the button's middle, as laid out. A car is its icon, not its button: at the
    /// whole width the bar lays each tab out as an icon with its name beside it (the icon 27 pt left of the button's
    /// middle, logged on the stand-in), beside the player with the name under it, and the rail has the icon alone.
    /// Moved by their buttons' middles, the icons stood 27 pt short of the rail's and jumped there as the rail took
    /// over, the names sticking out of the glass meanwhile (filmed; C100's logs followed the buttons' middles, which
    /// did arrive).
    static func iconOffset(in button: UIView) -> CGPoint {
        guard let icon = icon(in: button) else { return .zero }
        let centre = layoutCentre(icon, in: button)
        return CGPoint(x: centre.x - button.bounds.midX, y: centre.y - button.bounds.midY)
    }

    /// A tab button's icon.
    static func icon(in button: UIView) -> UIImageView? {
        var icon: UIImageView?
        func visit(_ view: UIView) {
            guard icon == nil, !view.isHidden else { return }
            if let image = view as? UIImageView, view.bounds.width > 1 {
                icon = image
                return
            }
            view.subviews.forEach(visit)
        }
        button.subviews.forEach(visit)
        return icon
    }

    static func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    /// One step of a spring toward `target` (SwiftUI's `spring(duration:bounce:)`, stepped finely).
    static func spring(_ x: inout CGFloat, _ v: inout CGFloat, to target: CGFloat, dt: Double, duration: Double, bounce: Double) {
        let omega = 2 * Double.pi / duration
        let damping = 2 * (1 - bounce) * omega
        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            let pull = omega * omega * Double(target - x) - damping * Double(v)
            v += CGFloat(pull * h)
            x += v * CGFloat(h)
            left -= h
        }
    }
}

/// The mini-player's return at the close beside the app (C88). The system's accessory is off beside the player
/// and comes back only once the tab bar's train is home; meanwhile the app's own copy slides in from the trailing
/// edge to its place with the app's widening (frame by frame, so a close taken back sends it out again), its art
/// left out while now playing's cover flies into it. Once the train is home the system's accessory is switched on
/// under it, held out of sight (its holder's alpha) until it's laid out, then shown as the copy goes, in one update.
@MainActor @Observable
final class SplitMiniReturn {
    static let shared = SplitMiniReturn()

    /// The accessory stays off from the close's start until the train is home (`MainTabView.showsAccessory`).
    private(set) var keepsAccessoryAway = false
    /// Where the copy is drawn at its place (the accessory's, in the window), while it's drawn.
    private(set) var frame: CGRect?
    /// How far right of its place the copy starts.
    private(set) var travel: CGFloat = 0
    /// 0 off at the trailing edge, 1 at its place.
    private(set) var progress: CGFloat = 0
    /// The accessory's place at rest, read as now playing opens (`PlayerOpening.open`).
    @ObservationIgnored var place: CGRect?
    /// This close lands in the Duo's circle, not the mini-player (C90, D272): no copy slides in.
    @ObservationIgnored var landsInCircle = false
    @ObservationIgnored private var turn = 0
    /// The accessory's holders made transparent here, all put back (C90: the holder read later could be another
    /// view, and one left transparent hid the mini-player for good).
    @ObservationIgnored private var held: [UIView] = []

    /// The close beside the app has started.
    func closing() {
        turn += 1
        keepsAccessoryAway = true
    }

    /// Each frame of the train: `master` is how far the app is narrowed (1 beside the player, 0 its whole width).
    func follow(master: CGFloat, closing: Bool) {
        if frame == nil {
            guard closing, keepsAccessoryAway, !landsInCircle, let place,
                  let width = UIKitTabBar.controller?.view.window?.bounds.width else { return }
            frame = place
            travel = width - place.minX
        }
        let shown = 1 - master
        if shown != progress { progress = shown }
        if !closing, master >= 0.999 { frame = nil }
    }

    /// The train is home: the system's accessory comes back under the copy, and takes its place once laid out.
    func trainHome() {
        guard keepsAccessoryAway else { return }
        turn += 1
        let mine = turn
        guard !landsInCircle else {
            // The circle stands in for it (`DuoChrome.foldAtOnce`): nothing to hand over.
            keepsAccessoryAway = false
            frame = nil
            return
        }
        hold()
        keepsAccessoryAway = false
        Task { @MainActor in
            for _ in 0..<45 {
                await DuoSplitChrome.frames(1)
                guard turn == mine else { return }
                hold()
                if UIKitTabBar.accessoryFrame() != nil, UIKitTabBar.accessoryIsSettled() { break }
            }
            guard turn == mine else { return }
            release()
            frame = nil
        }
    }

    /// An open from the whole width, a posture change, Reduce Motion: the copy goes and the accessory is itself.
    func cancel() {
        turn += 1
        keepsAccessoryAway = false
        release()
        frame = nil
    }

    private func hold() {
        guard let holder = UIKitTabBar.accessoryHolderNow() else { return }
        holder.alpha = 0
        if !held.contains(where: { $0 === holder }) { held.append(holder) }
    }

    private func release() {
        for view in held { view.alpha = 1 }
        held = []
        UIKitTabBar.accessoryHolderNow()?.alpha = 1
    }
}

/// The mini-player's copy sliding back in beside the app (`SplitMiniReturn`), over the tabs.
struct SplitMiniReturnCopy: View {
    let onOpen: () -> Void
    @Environment(PlayerOpening.self) private var nowPlaying: PlayerOpening?
    private var model: SplitMiniReturn { .shared }

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let frame = model.frame {
                    // The art shows once now playing has closed: its cover flies into this place until then.
                    PlayerBar(hidesArt: nowPlaying?.isPresented == true, onOpen: onOpen)
                        .frame(width: frame.width, height: frame.height)
                        .clipShape(.capsule)
                        .appGlass(in: .capsule)
                        .position(x: frame.midX + model.travel * (1 - model.progress), y: frame.midY)
                        .accessibilityHidden(true)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// One of the toolbar's glass capsules, as `DuoSplitChrome` finds it.
@MainActor
struct ToolbarGlass {
    let view: UIView
    let frame: CGRect
    let isInNavigationBar: Bool
    var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}

/// The toolbar's buttons moving between the strip and the half's navigation bar (C83's follow-up): the system
/// moves them at once, on the frame the bar changes kind. Once found in their new place, they're drawn back
/// where they were and spring from there to their place (0.45 s with the train's small jiggle; no fade since C88).
/// Their place itself moves with the app's spring, so the offset alone animates: the two add up to one path.
@MainActor
final class ToolbarFlight: NSObject {
    static private(set) var current: ToolbarFlight?
    /// The longest it waits for the buttons to show in their new place.
    static let lookFor: CFTimeInterval = 0.6

    private let starts: [CGPoint]
    private var faded: [UIView]
    private let targets: () -> [ToolbarGlass]
    /// The title's frame before the change, and where to find it after (the open: it's drawn bigger in the
    /// half beside the player than beside the strip, and UIKit changes it at once).
    private let title: (from: CGRect, find: () -> UIView?)?
    /// Runs on the frame they're found and drawn back where they were (the open's picture of them goes then).
    private var onFound: (() -> Void)?
    private var moved: [UIView] = []
    private var titleView: UIView?
    private var link: CADisplayLink?
    private let created = CACurrentMediaTime()

    private init(starts: [CGPoint], faded: [UIView], targets: @escaping () -> [ToolbarGlass], title: (CGRect, () -> UIView?)?,
                 onFound: (() -> Void)?) {
        self.title = title.map { (from: $0.0, find: $0.1) }
        self.onFound = onFound
        self.starts = starts
        self.faded = faded
        self.targets = targets
    }

    /// `from`: where the buttons' capsules were (their centres in the window), in the order `targets` gives.
    static func start(from starts: [CGPoint], faded: [UIView], targets: @escaping () -> [ToolbarGlass],
                      title: (CGRect, () -> UIView?)? = nil, onFound: (() -> Void)? = nil) {
        current?.finish()
        guard !starts.isEmpty, !UIAccessibility.isReduceMotionEnabled else { return }
        let flight = ToolbarFlight(starts: starts, faded: faded, targets: targets, title: title, onFound: onFound)
        for view in faded { view.alpha = 0 }
        current = flight
        // Found at once if they're there already (the strip at the close's end), else looked for every frame.
        guard !flight.lookOnce() else { return }
        let link = CADisplayLink(target: flight, selector: #selector(tick))
        link.runsAtFullRate()
        link.add(to: .main, forMode: .common)
        flight.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if lookOnce() { return }
        if CACurrentMediaTime() - created > Self.lookFor { finish() }
    }

    /// Whether the buttons were found in their new place; if so, sends them on their way.
    private func lookOnce() -> Bool {
        let found = targets()
        guard !found.isEmpty, found.count >= starts.count || CACurrentMediaTime() - created > 0.1 else { return false }
        link?.invalidate()
        link = nil
        for (glass, start) in zip(found, starts) {
            let view = glass.view
            view.layer.removeAllAnimations()
            view.transform = CGAffineTransform(translationX: start.x - glass.centre.x, y: start.y - glass.centre.y)
            moved.append(view)
        }
        for view in faded { view.alpha = 1 }
        faded = []
        // The title, drawn at its old size and place, springs to its new ones.
        if let title, let view = title.find(), let window = view.window, view.bounds.height > 1 {
            let now = view.convert(view.bounds, to: window)
            let scale = title.from.height / now.height
            if abs(scale - 1) > 0.02 {
                view.layer.removeAllAnimations()
                view.transform = CGAffineTransform(translationX: title.from.midX - now.midX, y: title.from.midY - now.midY)
                    .scaledBy(x: scale, y: scale)
                titleView = view
            }
        }
        UIView.animate(springDuration: 0.45, bounce: 0.15, options: [.allowUserInteraction]) {
            for view in moved { view.transform = .identity }
            titleView?.transform = .identity
        } completion: { [weak self] _ in
            guard let self, Self.current === self else { return }
            Self.current = nil
        }
        onFound?()
        onFound = nil
        return true
    }

    /// Ends it at once: the buttons in their places.
    func finish() {
        link?.invalidate()
        link = nil
        for view in faded { view.alpha = 1 }
        for view in moved {
            view.layer.removeAllAnimations()
            view.transform = .identity
            view.alpha = 1
        }
        titleView?.layer.removeAllAnimations()
        titleView?.transform = .identity
        titleView = nil
        faded = []
        moved = []
        if Self.current === self { Self.current = nil }
    }
}

/// Counts frames of the display, then resumes.
@MainActor
private final class FrameWait: NSObject {
    private var left: Int
    private var done: CheckedContinuation<Void, Never>?
    private var link: CADisplayLink?

    init(count: Int, done: CheckedContinuation<Void, Never>) {
        left = count
        self.done = done
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        left -= 1
        guard left <= 0 else { return }
        link.invalidate()
        self.link = nil
        done?.resume()
        done = nil
    }
}

#if DEBUG
extension DuoSplitChrome {
    /// `-UITestScrollPage <points>` (C90, for films): 3 s after the launch the shown tab's page scrolls down this far,
    /// as a finger would (the Duo's circle folds, the titles go inline). XCUITest can't reach the inner display.
    static func scrollIfAsked() async {
        let points = UserDefaults.standard.double(forKey: "UITestScrollPage")
        guard points > 0 else { return }
        try? await Task.sleep(for: .seconds(3))
        guard let page = UIKitTabBar.controller?.selectedViewController?.view else { return }
        var best: UIScrollView?
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + points,
               scroll.bounds.width > (best?.bounds.width ?? 0) { best = scroll }
            view.subviews.forEach(visit)
        }
        visit(page)
        guard let best else { return }
        best.setContentOffset(CGPoint(x: best.contentOffset.x, y: best.contentOffset.y + points), animated: true)
    }
}
#endif

/// The close beside the app played as the open backwards (C90): where the toolbar's buttons, the title and the
/// circle are drawn on its way. `master` is the split's value: 1 beside the player, 0 the app at its whole width.
nonisolated enum SplitCloseGeometry {
    /// How far a navigation bar button laid out at `laidOut` is drawn moved, so it's `master` of the way from its
    /// place in the strip to there.
    static func towardStrip(laidOut: CGPoint, strip: CGPoint, master: CGFloat) -> CGVector {
        let k = 1 - min(max(master, 0), 1)
        return CGVector(dx: (strip.x - laidOut.x) * k, dy: (strip.y - laidOut.y) * k)
    }

    /// A glass capsule's frame on the same way, its place and its shape, from `strip`'s to `laidOut`.
    static func frame(laidOut: CGRect, strip: CGRect, master: CGFloat) -> CGRect {
        let m = min(max(master, 0), 1)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * m }
        return CGRect(x: mix(strip.minX, laidOut.minX), y: mix(strip.minY, laidOut.minY),
                      width: mix(strip.width, laidOut.width), height: mix(strip.height, laidOut.height))
    }

    /// C99: where the title's text is drawn on the same way: its leading edge, its middle and its width go from
    /// `strip`'s (the whole width's) to `beside`'s (beside the player), its height with the width (the text keeps
    /// its shape).
    static func titleFrame(beside: CGRect, strip: CGRect, master: CGFloat) -> CGRect {
        let m = min(max(master, 0), 1)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * m }
        let width = mix(strip.width, beside.width)
        let height = beside.width > 0 ? beside.height * width / beside.width : beside.height
        let midY = mix(strip.midY, beside.midY)
        return CGRect(x: mix(strip.minX, beside.minX), y: midY - height / 2, width: width, height: height)
    }

    /// C99: the transform (about the title control's centre, `controlCentre`, in the window) that draws the label laid
    /// out at `label` with its leading edge, middle and width at `to`'s.
    static func titleTransform(label: CGRect, controlCentre: CGPoint, to: CGRect) -> CGAffineTransform {
        guard label.width > 0 else { return .identity }
        let scale = to.width / label.width
        let tx = to.minX - (controlCentre.x + scale * (label.minX - controlCentre.x))
        let ty = to.midY - (controlCentre.y + scale * (label.midY - controlCentre.y))
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
    }

    /// C104 (D280 (3), D279 (1)): how far along its own way tab `index` of `count` is when the glass is at `master`
    /// (1 beside the player, 0 in the rail). The tabs go as a train, in their order at every frame, both ways: the
    /// first tab is always the furthest toward the player and each one after it `carGap` of the way behind at the
    /// rail's end, less and less toward the player, where they all arrive with the glass. So on a close the last tab
    /// reaches the rail first and the first one last; on an open the first leaves first. A pure function of `master`
    /// that only rises with it: a close is the open played backwards, a reversal turns every tab round where it is,
    /// and none steps back. Each tab leaves and reaches its rail slot with no speed (`softStart`): the landing's
    /// settle, a soft arrival one tab after the other, with nothing left to jump at the hand-over to the rail.
    static func carProgress(_ master: CGFloat, index: Int, count: Int) -> CGFloat {
        let m = min(max(master, 0), 1)
        let late = carEase + carGap * CGFloat(max(index, 0))
        return min(max(softStart(m - late) / (1 - late), 0), 1)
    }

    /// How much of its way each tab is behind the one before it at the rail's end.
    static let carGap: CGFloat = 0.03
    /// Half the stretch of `master` over which a tab gathers or loses its speed at its rail slot.
    static let carEase: CGFloat = 0.03

    /// `x` from `carEase` up, 0 below `-carEase`, and between them the curve that leaves 0 with no slope and meets
    /// `x` at its own slope.
    private static func softStart(_ x: CGFloat) -> CGFloat {
        if x >= carEase { return x }
        if x <= -carEase { return 0 }
        return (x + carEase) * (x + carEase) / (4 * carEase)
    }

    /// C100: a car's landing in its rail slot after the hand-over: the share of `residual` (the slot to where it was
    /// drawn) still to go, 1, and how fast that share falls from the car's `speed` (points a second), never growing.
    static func landing(residual: CGPoint, speed: CGPoint) -> (share: CGFloat, velocity: CGFloat) {
        let length = residual.x * residual.x + residual.y * residual.y
        guard length > 0.25 else { return (0, 0) }
        // The speed along the way left, as a share of it a second (negative: toward the slot).
        let along = (speed.x * residual.x + speed.y * residual.y) / length
        return (1, min(along, 0))
    }

    /// C99: UIKit has laid the title out at the whole width's frame (within half a point), so it can be drawn as laid out.
    static func titleArrived(laidOut: CGRect, strip: CGRect) -> Bool {
        abs(laidOut.minX - strip.minX) <= 0.5 && abs(laidOut.midY - strip.midY) <= 0.5 && abs(laidOut.width - strip.width) <= 0.5
    }

    /// The Duo's circle, centred over the rail's top tab `gap` above it (as `DuoFoldedPlayerBar` places it).
    static func circle(railTop: CGRect, size: CGFloat, gap: CGFloat) -> CGRect {
        CGRect(x: railTop.midX - size / 2, y: railTop.minY - gap - size, width: size, height: size)
    }
}

/// When the bar shrinks beside the player: after a scroll down of `travel` points past `start`, until the top of
/// the page (C92, D272: a scroll back up no longer restores it; the bar stays small until the top, as the system's
/// minimise does elsewhere). Small back-and-forth movements change nothing.
nonisolated struct TabBarShrinkRule: Equatable, Sendable {
    /// Below this offset (from the top of the page) the bar is never shrunk.
    static let start: CGFloat = 40
    /// How far the page must move one way to change the bar.
    static let travel: CGFloat = 12

    private(set) var isShrunk = false
    private var last: CGFloat = 0
    /// Where the current way of moving began.
    private var turn: CGFloat = 0
    private var isGoingDown = true

    /// The page's offset from its top (0 at the top, more as it scrolls down). Returns whether the bar is shrunk.
    @discardableResult
    mutating func scrolled(to offset: CGFloat) -> Bool {
        defer { last = offset }
        if offset <= 2 {
            isShrunk = false
            turn = offset
            isGoingDown = true
            return isShrunk
        }
        guard offset != last else { return isShrunk }
        let down = offset > last
        if down != isGoingDown {
            isGoingDown = down
            turn = last
        }
        if down, !isShrunk, offset > Self.start, offset - turn >= Self.travel {
            isShrunk = true
        }
        return isShrunk
    }

    /// How far the bar's drawing moves down when it's scaled by `scale` about its middle, so that `foot` (from
    /// the bar's top, in a bar `height` tall) stays where it was.
    static func drop(scale: CGFloat, height: CGFloat, foot: CGFloat) -> CGFloat {
        (foot - height / 2) * (1 - scale)
    }

    /// What draws a bar of size `bar` (its middle at `middle` in a holder with bounds `holder`) at `scale` about that
    /// middle, its `foot` kept in place: the holder's `sublayerTransform`, which works about the holder's own middle.
    static func transform(scale: CGFloat, bar: CGSize, foot: CGFloat, middle: CGPoint, holder: CGRect) -> CATransform3D {
        guard scale != 1 else { return CATransform3DIdentity }
        let x = middle.x - holder.midX, y = middle.y - holder.midY
        return CATransform3DConcat(
            CATransform3DMakeScale(scale, scale, 1),
            CATransform3DMakeTranslation(x * (1 - scale), y * (1 - scale) + drop(scale: scale, height: bar.height, foot: foot), 0)
        )
    }

    /// Forgets the page (another page, another tab): the next offset starts afresh, and the bar is restored.
    mutating func reset() {
        self = TabBarShrinkRule()
    }

    /// Takes `offset` as where the page stands, without it counting as a scroll (D282): the bar stays as it is, and
    /// only a move from here changes it.
    mutating func rebase(to offset: CGFloat) {
        last = offset
        turn = offset
        isGoingDown = true
    }
}

/// Whether the bar may shrink now: the split with now playing beside the app (set by `MainTabView`). Shared
/// rather than in the environment, so pages pushed in any tab's stack read it too.
@MainActor @Observable
final class DuoSplitShrink {
    static let shared = DuoSplitShrink()
    var isEnabled = false {
        didSet {
            guard isEnabled != oldValue else { return }
            rule.reset()
            startsAfresh = true
            if !isEnabled { DuoSplitChrome.shrink(false, animated: false) }
        }
    }
    @ObservationIgnored private var rule = TabBarShrinkRule()
    /// The next offset reported is where the page stands as split view opens, not a scroll (D282).
    @ObservationIgnored private var startsAfresh = false

    /// D282 (the owner, 1.1.1 (7)): split view opens with the tabs at full size, whatever the page's offset; they
    /// shrink only once the app's half is scrolled beside the player. A page already scrolled down as the player
    /// opened counted as a scroll down from its top (logged: the bar at 1.00 through the open, 0.70 on the frame
    /// after it, with no frames between: the rule had shrunk it while the train ran, and the train's end drew it so
    /// at once). Now the offset at the open, and every one the page reports while the split still moves (it reflows
    /// as it narrows), is only where a scroll starts from.
    func scrolled(to offset: CGFloat) {
        guard isEnabled else { return }
        if startsAfresh || SplitTrain.current != nil {
            startsAfresh = false
            rule.rebase(to: offset)
            return
        }
        let wasShrunk = rule.isShrunk
        if rule.scrolled(to: offset) != wasShrunk { DuoSplitChrome.shrink(rule.isShrunk) }
    }

    /// The bar drawn as the rule has it, at once (C103: after a train that ended beside the player).
    func restore() {
        guard isEnabled else { return }
        DuoSplitChrome.shrink(rule.isShrunk, animated: false)
    }
}

extension View {
    /// Beside the player on the Duo's inner display, scrolling this page down shrinks the tab bar a little
    /// (`TabBarShrinkRule`); elsewhere it does nothing.
    func shrinksTabBarBesidePlayer() -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            DuoSplitShrink.shared.scrolled(to: offset)
        }
    }
}

