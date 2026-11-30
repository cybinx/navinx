import PlaybackKit
import SubsonicKit
import SwiftUI
import os

private let duoLog = Logger(subsystem: "com.cybinx.navinx.app", category: "duo")

// The mini-player on the iPhone Duo's cover display (C17, D78; the melt, C26, D104).
//
// The system's bottom capsule stays in the content pane, but on this display the side rail never
// folds (the system's minimise on scroll does nothing there: `docs/log/C14.md`), so the fold is built
// here. Scrolling a page down by about as much as the system needs (70 pt) folds the mini-player, and a
// page that arrives at its top brings it back (C82: a tap on the circle opens now playing instead; a tap on
// landscape's small capsule still unfolds it):
// - Portrait: the capsule goes and the album cover stands in the strip as its own glass circle, above the
//   side rail, centred on it. The strip has little room. A tap opens now playing, grown out of the circle
//   and back into it (C82); a long press pops out Previous, Play/Pause and Next beside it.
// - Landscape: the capsule shrinks to its inline form (the cover, the title and play/pause) in the
//   content pane's foot.
//
// The fold melts (C26): the system draws the accessory, out of SwiftUI's reach, so at the fold it's
// switched off with no animation and an identical copy is put in its place, which then turns into the
// circle (or the small capsule), one glass whose frame and corners animate, the cover moving with it. The
// unfold is the same backwards, ending with the system's accessory switched back on under the copy. With
// Reduce Motion it cross-fades.
//
// In portrait the copy moves like a water drop (C30 bug 19, the user's): it gathers into a drop running
// right along the foot of the page to the strip, rises up the strip to its place above the rail, and lands
// there with a little jiggle; the unfold runs the other way, down the strip and left into the capsule
// (`DuoDrop`). Landscape's small capsule keeps C26's straight melt.
//
// C87 (the owner: "all animations should be reversible"): the drop's progress is driven frame by frame
// (`ProgressDrive`), so the top of the page reached mid-fold, or a scroll down mid-unfold, turns it round where
// it is (the gate swaps the running animation for its reverse, `ChromeGate.reverse`). The circle's long press
// (0.22 s) widens its own glass to the left into Previous, Play/Pause and Next as the art slides along its
// leading edge, and back. A hold on the folded Search parks the circle under the rail (`holdSearch`); a scroll
// brings it back. After a posture flip the fold follows the page from where it is (`railReturned`).

/// Whether the mini-player is folded, what the overlay draws, and how far the page has gone down.
@MainActor @Observable
final class DuoChrome {
    /// What the overlay draws over the system's accessory.
    enum Stage {
        /// Nothing: the system's accessory shows.
        case none
        /// The copy of the accessory's capsule, where the accessory was.
        case capsule
        /// The circle (portrait) or the small capsule (landscape).
        case folded
    }

    /// Folded, or on its way there: what the last animation started went to.
    private(set) var isFolded = false
    private(set) var stage = Stage.none
    /// The system's accessory is switched off (once the copy covers it).
    private(set) var hidesAccessory = false
    /// The system accessory's frame in the window, where the copy goes.
    private(set) var accessoryFrame: CGRect = .zero
    /// Where portrait's drop is on its way (`DuoDrop`): 0 the capsule, 1 landed in the circle. C87: driven frame
    /// by frame (`ProgressDrive`), so a reversal turns the drop round where it is.
    private(set) var dropProgress: CGFloat = 0
    /// The circle's long press has popped out Previous, Play/Pause and Next (C82).
    private(set) var showsControls = false
    /// The page's buttons in the strip are folded into their first one (C86, `StripButtons`): set as the fold
    /// starts upright, cleared as the unfold starts.
    private(set) var foldsStrip = false
    /// The cover display is upright (set by the circle's overlay): only then does the strip fold.
    var isUpright = true
    /// The window has the side rail (the cover display; set by the circle's overlay, C87): only then does the
    /// mini-player fold.
    var hasRail = true
    /// The circle is parked under the rail while a hold on the folded Search has spread the strip's group out
    /// again (C87): what the last park or unpark went to.
    private(set) var circleParked = false
    /// How far the circle has gone down under the rail: 0 in its place, 1 parked. Driven frame by frame.
    private(set) var parkProgress: CGFloat = 0
    /// While a tab in the rail is held (and until what it grew settles back), the top of what the rail draws, in
    /// the window (C92, `RailPress`): the circle keeps clear of it. Nil otherwise.
    var railReach: CGFloat?
    /// C104 (D280 (9), `DuoCirclePlace`): the keyboard's top edge in the window while it is up over the circle's
    /// strip, and the foot of the lowest of the page's own buttons in the strip (nil with none, or on a page that
    /// folds them itself, D271). The circle keeps clear of both.
    var keyboardTop: CGFloat?
    var stripFoot: CGFloat?
    /// The rules leave the circle no room (`DuoCirclePlace.Answer.away`): it fades out where it is (C107: no longer
    /// under the rail, which looked like the tab bar covering it).
    private(set) var isCovered = false

    /// What the page last asked for (C41: the newest ask only, never a list). The gate lets one fold or
    /// unfold run at a time; when it opens, this says which, if any, comes next.
    @ObservationIgnored private var wantsFolded = false
    /// The view holding the system's accessory, made transparent at the fold so the drop can leave at once
    /// (C82); its alpha is put back before the accessory is switched on again.
    @ObservationIgnored private weak var hiddenAccessory: UIView?
    /// Bumped by every fold, unfold and reset: a step of one that a reset has dropped does nothing more.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var lastOffset: CGFloat = 0
    @ObservationIgnored private var downRun: CGFloat = 0
    /// The page's offset as last reported, with the rail or without (C87: the rail's return folds from it).
    @ObservationIgnored private var pageOffset: CGFloat = 0
    /// Where the page was when the circle parked.
    @ObservationIgnored private var parkedAt: CGFloat = 0
    /// The fold or unfold running now, if it can be turned round (C87).
    @ObservationIgnored private var running: Running?
    /// How many pages on screen have a strip group that folds (`StripButtons`, C87).
    @ObservationIgnored private var stripGroups = 0
    @ObservationIgnored private let dropDrive = ProgressDrive()
    @ObservationIgnored private let parkDrive = ProgressDrive()
    private let gate: ChromeGate

    private struct Running {
        let token: ChromeGate.Token
        let folds: Bool
        let phase: Phase
    }

    /// The fold's steps: the copy put over the accessory, the melt, and (the unfold's end) the accessory back.
    private enum Phase { case copy, melt, handOver }

    init(gate: ChromeGate = .shared) {
        self.gate = gate
        dropDrive.apply = { [weak self] in self?.dropProgress = $0 }
        parkDrive.apply = { [weak self] in self?.parkProgress = $0 }
    }

    /// How far down a page goes before the mini-player folds (the system's own is 65 to 75 pt).
    static let foldDistance: CGFloat = 70
    /// From a reset (a posture flip) until the rail's return has been read (C90).
    @ObservationIgnored private var railPending = false
    /// A posture flip took the circle away and it folds back once the rail is laid out (the page is still
    /// scrolled): a close of now playing waits for it (C90, C87's note).
    var refoldPending: Bool { railPending && hasRail && !isFolded && pageOffset > Self.foldDistance }

    /// How far a page moves before a parked circle comes back (C87).
    static let unparkDistance: CGFloat = 12
    /// Landscape's melt (C26: a little bounce, as a drop settling).
    static let melt = Animation.spring(duration: 0.45, bounce: 0.15)
    static let fade = Animation.easeInOut(duration: 0.2)
    /// How long the system takes to fade its accessory out or in, which it does whatever the transaction
    /// says (measured in C26): the copy covers it meanwhile.
    private static let accessoryFade: Duration = .milliseconds(220)

    /// A page's vertical scroll offset, 0 at its top. A page that can't scroll reports 0.
    func scrolled(to offset: CGFloat) {
        defer {
            lastOffset = offset
            pageOffset = offset
        }
        // The page moving closes the circle's buttons (C82); C92: the same touch scrolls it, nothing catches it.
        if offset != lastOffset { hideControls() }
        if offset <= 1 {
            unfold()
            return
        }
        // A parked circle comes back as the page moves (C87).
        if circleParked, abs(offset - parkedAt) >= Self.unparkDistance { unpark() }
        let change = offset - lastOffset
        if change < 0 {
            downRun = 0
        } else {
            downRun += change
            if downRun > Self.foldDistance, !wantsFolded { fold() }
        }
    }

    /// A page's offset, reported with the rail or without it (the inner display, the phone): without, it is
    /// only kept, so the rail's return can fold from where the page is (C87).
    func pageMoved(to offset: CGFloat, hasRail: Bool) {
        if hasRail {
            scrolled(to: offset)
        } else {
            lastOffset = offset
            pageOffset = offset
        }
    }

    func fold() {
        // Only with the rail (C87): a fold asked as the rail goes would run into a window without it.
        guard hasRail else { return }
        wantsFolded = true
        look()
    }

    func unfold() {
        downRun = 0
        wantsFolded = false
        hideControls()
        look()
    }

    /// The rail is laid out again after a posture flip (the Duo opened and closed, C87): `reset()` brought the
    /// system's mini-player back, so with the page still scrolled past the fold distance it folds again, from
    /// where the page is now (it used to wait for a new 70 pt run).
    func railReturned() {
        railPending = false
        guard hasRail else { return }
        downRun = 0
        duoLog.debug("duo rail back, page at \(self.pageOffset)")
        if pageOffset > Self.foldDistance, !wantsFolded { fold() }
    }

    /// The long press on the circle: its buttons pop out (C82). Only on the circle at rest.
    func showControls() {
        guard stage == .folded, isFolded, !showsControls, !circleParked, !isCovered, parkProgress == 0, running == nil else { return }
        withAnimation(Self.controlsOut) { showsControls = true }
    }

    /// The page moving, a swipe back on the row, a tap on its art or a second press, the player opening, the
    /// unfold (C92: no longer a button pressed, nor a touch elsewhere). `then` runs once the art is back in the
    /// circle (at once if the buttons weren't out).
    func hideControls(then done: (() -> Void)? = nil) {
        guard showsControls else {
            done?()
            return
        }
        withAnimation(Self.controlsIn) { showsControls = false } completion: { done?() }
    }

    /// C87 (the owner: about 0.5 s from the touch to open, "attached to the icon"): after the 0.22 s press, the
    /// glass widens out of the circle in 0.28 s with a little bounce, and closes back without one. A spring, so
    /// a press or a tap mid-way plays it back from where it is.
    static let controlsOut = Animation.spring(duration: 0.28, bounce: 0.12)
    static let controlsIn = Animation.spring(duration: 0.26, bounce: 0)

    /// Starts the one animation the page now calls for, if the gate is open (C41). Closed (a fold or unfold
    /// still running), nothing starts and the gate calls this again once it has completed. C87: the one
    /// exception is a reversal of the drop running now (the page back at its top mid-fold, or scrolled down
    /// mid-unfold): the gate swaps it for the other way round and the drop turns where it is.
    ///
    /// C82: no longer waits for the finger to lift. C26 measured the root overlay not drawing while a page's
    /// scroll view tracked a finger; since C78 put the tabs and this overlay in a hosting controller of their
    /// own (`OverTabs.swift`) it draws under the finger (filmed on the cover display, a drag held 4 s: the
    /// drop ran and landed before the lift), so the fold starts as the page passes `foldDistance`.
    private func look() {
        guard wantsFolded != isFolded else { return }
        let folds = wantsFolded
        let kind: ChromeGate.Kind = folds ? .fold : .unfold
        if let run = running, run.folds != folds, let token = gate.reverse(run.token, to: kind) {
            duoLog.debug("duo turned round to \(folds ? "fold" : "unfold")")
            isFolded = folds
            turn += 1
            turnRound(from: run.phase, folds: folds, token, turn)
            return
        }
        guard let token = gate.start(kind, orLater: { [weak self] in self?.look() }) else {
            duoLog.debug("duo \(folds ? "fold" : "unfold") held")
            return
        }
        isFolded = folds
        turn += 1
        if folds { runFold(token, turn) } else { runUnfold(token, turn) }
    }

    private func finish(_ token: ChromeGate.Token, _ mine: Int) {
        guard turn == mine else { return }
        running = nil
        gate.finished(token)
    }

    private func runFold(_ token: ChromeGate.Token, _ mine: Int) {
        duoLog.debug("duo fold")
        running = Running(token: token, folds: true, phase: .copy)
        Task { @MainActor in
            guard turn == mine else { return }
            guard !UIAccessibility.isReduceMotionEnabled, let frame = UIKitTabBar.accessoryFrame() else {
                running = nil
                foldStrip(true, reduceMotion: true)
                dropDrive.sync(1)
                withAnimation(Self.fade) {
                    hidesAccessory = true
                    stage = .folded
                    dropProgress = 1
                } completion: { self.finish(token, mine) }
                return
            }
            accessoryFrame = frame
            duoLog.debug("duo copy at \(String(describing: frame))")
            // The copy goes over the accessory first (a frame for it to be drawn), then the accessory goes
            // under it. C82: the view holding the accessory is made transparent at once, so the copy can melt
            // straight away rather than cover the system's 0.2 s fade; without that view (another
            // hierarchy) it waits for the fade as before.
            withTransaction(\.disablesAnimations, true) { stage = .capsule }
            dropDrive.jump(to: 0)
            try? await Task.sleep(for: Self.copyFrame)
            guard turn == mine else { return }
            // C104 (C103's leftover: the drop skipping over late frames). Switching the system's accessory off lays
            // every page out again, the costliest frames of the fold, and it was done as the drop set off (filmed for
            // C103: frames 0.20 and 0.13 s apart at its start). Its holder is transparent at once, which is all the
            // drop needs; the accessory itself is switched off once the drop has landed, when nothing moves.
            hideAccessoryAtOnce(switchingOff: Self.switchesOffEarly)
            if hiddenAccessory == nil {
                try? await Task.sleep(for: Self.accessoryFade)
                guard turn == mine else { return }
            }
            melt(folds: true, token, mine)
        }
    }

    private func runUnfold(_ token: ChromeGate.Token, _ mine: Int) {
        duoLog.debug("duo unfold")
        hideControls()
        circleParked = false
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        guard stage == .folded, !reduceMotion, accessoryFrame.width > 1 else {
            running = nil
            // The strip's buttons spread out as the circle leaves (C86).
            foldStrip(false, reduceMotion: reduceMotion)
            restoreAccessory()
            dropDrive.sync(0)
            parkDrive.sync(0)
            withAnimation(Self.fade) {
                hidesAccessory = false
                stage = .none
                dropProgress = 0
                parkProgress = 0
            } completion: { [weak self] in self?.finish(token, mine) }
            return
        }
        melt(folds: false, token, mine)
    }

    /// A fold or unfold turned round mid-way (C87): from where the drop is, never from a jump.
    private func turnRound(from phase: Phase, folds: Bool, _ token: ChromeGate.Token, _ mine: Int) {
        if folds {
            // The accessory already switched back on (the unfold's end): hidden again at once, under the copy.
            if phase == .handOver { hideAccessoryAtOnce() }
            melt(folds: true, token, mine)
        } else if phase == .copy {
            // Not melting yet: the copy is still over the capsule.
            handOver(token, mine)
        } else {
            hideControls()
            circleParked = false
            melt(folds: false, token, mine)
        }
    }

    /// The drop on its way: to the circle (1) or back to the capsule (0), from where it is, with the strip's
    /// group folding or spreading out alongside (C86). The progress runs evenly; `DuoDrop` eases each leg
    /// itself. (Landscape's capsule animates `stage` with its own spring.)
    private func melt(folds: Bool, _ token: ChromeGate.Token, _ mine: Int) {
        duoLog.debug("duo melt \(folds ? "in" : "out") from \(self.dropDrive.value)")
        running = Running(token: token, folds: folds, phase: .melt)
        foldStrip(folds, reduceMotion: false)
        // (Plainly: landscape's capsule animates the change itself.)
        stage = folds ? .folded : .capsule
        if !folds { dropDrive.jump(to: DuoDrop.unfoldStart(from: dropDrive.value)) }
        dropDrive.run(to: folds ? 1 : 0, speed: folds ? DuoDrop.foldSpeed : DuoDrop.unfoldSpeed) { [weak self] in
            guard let self, self.turn == mine else { return }
            if folds {
                // (The accessory, out of sight since the drop left, is switched off now it has landed.)
                if !self.hidesAccessory { withTransaction(\.disablesAnimations, true) { self.hidesAccessory = true } }
                self.finish(token, mine)
            } else {
                self.handOver(token, mine)
            }
        }
    }

    /// The unfold's end: the system's accessory comes back under the copy, which goes once it has faded in.
    private func handOver(_ token: ChromeGate.Token, _ mine: Int) {
        running = Running(token: token, folds: false, phase: .handOver)
        restoreAccessory()
        withTransaction(\.disablesAnimations, true) { hidesAccessory = false }
        Task { @MainActor in
            try? await Task.sleep(for: Self.accessoryFade)
            guard self.turn == mine else { return }
            self.parkDrive.jump(to: 0)
            self.dropDrive.jump(to: 0)
            withTransaction(\.disablesAnimations, true) { self.stage = .none }
            self.finish(token, mine)
        }
    }

    /// Straight back to the system's accessory (the strip went away or came back: a posture flip, a rotation
    /// to a phone-like layout).
    func reset() {
        railPending = true
        downRun = 0
        isFolded = false
        wantsFolded = false
        turn += 1
        running = nil
        gate.reset()
        restoreAccessory()
        StripFoldMotion.finish()
        dropDrive.jump(to: 0)
        parkDrive.jump(to: 0)
        withTransaction(\.disablesAnimations, true) {
            foldsStrip = false
            showsControls = false
            circleParked = false
            isCovered = false
            hidesAccessory = false
            railReach = nil
            stage = .none
        }
    }

    /// C90 (D272): now playing closed beside the app by a sideways swipe lands in the circle. Folded at once while
    /// the player still covers it (the circle shows as the close ends, the cover flying into it); `accessory` is
    /// the mini-player's place, where a later unfold melts out to.
    func foldAtOnce(accessory: CGRect?) {
        guard hasRail else { return }
        downRun = 0
        wantsFolded = true
        isFolded = true
        turn += 1
        running = nil
        gate.reset()
        if let accessory, accessory.width > 1 { accessoryFrame = accessory }
        dropDrive.jump(to: 1)
        parkDrive.jump(to: 0)
        withTransaction(\.disablesAnimations, true) {
            showsControls = false
            circleParked = false
            hidesAccessory = true
            stage = .folded
            if isUpright { foldsStrip = true }
        }
    }

    // MARK: The strip's group and the parked circle (C86, C87)

    /// A page whose strip group folds (`StripButtons`) is on screen, or went. Only such a page's buttons move
    /// with the fold (C87: Home's and the Library's two buttons were taken for a group, folded and snapped back).
    func stripGroupAppeared() {
        stripGroups += 1
        StripHold.install(for: self)
    }

    func stripGroupWent() {
        stripGroups = max(stripGroups - 1, 0)
    }

    var hasStripGroup: Bool { stripGroups > 0 }

    /// Whether a hold on the folded Search would spread the group out now.
    var holdsSearch: Bool {
        hasStripGroup && hasRail && isUpright && isFolded && stage == .folded && foldsStrip && !circleParked
            && running == nil
    }

    /// A hold on the folded Search (C87, the owner: "you should be able to HOLD the search button to bring them
    /// back; this temporarily hides the album circle under the tabs"): the group spreads out as at the top of
    /// the page and the circle slides down under the rail's top tab, still folded. The page moving brings it
    /// back (`scrolled`); the top of the page unfolds everything as before.
    func holdSearch() {
        guard holdsSearch else { return }
        duoLog.debug("duo park")
        hideControls()
        parkedAt = pageOffset
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        foldStrip(false, reduceMotion: reduceMotion)
        moveCircle(parked: true, reduceMotion: reduceMotion)
    }

    /// The page moved: the group folds into Search again and the circle slides back up, from where it is.
    private func unpark() {
        duoLog.debug("duo unpark")
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        foldStrip(true, reduceMotion: reduceMotion)
        moveCircle(parked: false, reduceMotion: reduceMotion)
    }

    /// Now playing is opening over a parked circle: back in place at once, under its cover.
    func unparkAtOnce() {
        guard circleParked || parkProgress > 0 else { return }
        parkDrive.jump(to: 0)
        withTransaction(\.disablesAnimations, true) {
            circleParked = false
            if isFolded, isUpright { foldsStrip = true }
        }
    }

    private func moveCircle(parked: Bool, reduceMotion: Bool) {
        if reduceMotion {
            // The circle fades out and in where it is (the overlay reads `circleParked`).
            parkDrive.jump(to: 0)
            withAnimation(Self.fade) { circleParked = parked }
            return
        }
        circleParked = parked
        parkDrive.run(to: parked ? 1 : 0, speed: 1 / DuoPark.duration) {}
    }

    /// C104 (D280 (9)), C107: what stands over the circle's place leaves it no room, or has gone. C104 slid it down
    /// under the rail, which the owner saw as the tab bar covering it (1.1.1 (8), the artist page); it now fades out
    /// where it is, taking no touches, and fades back in when there is room.
    func setCovered(_ covered: Bool) {
        guard covered != isCovered else { return }
        duoLog.debug("duo circle \(covered ? "has no room: fades" : "has room again")")
        if covered { hideControls() }
        withAnimation(Self.fade) { isCovered = covered }
    }

    /// The page's buttons in the strip fold into their first one, or spread out again (C86): the system morphs
    /// the glass in the app's spring and `StripFoldMotion` slides the icons; with Reduce Motion a cross-fade.
    /// Only upright: in landscape the strip has room. Runs inside the fold's or unfold's gate (D149, D151).
    /// C87: the state changes on every page (one pushed while folded shows folded), but only a page with a
    /// group that folds (`StripButtons`) has anything moved.
    private func foldStrip(_ folds: Bool, reduceMotion: Bool) {
        guard folds != foldsStrip, !folds || isUpright else { return }
        let moves = hasStripGroup
        if reduceMotion {
            if moves { StripFoldMotion.crossFade() }
            withTransaction(\.disablesAnimations, true) { foldsStrip = folds }
            return
        }
        if folds, moves {
            StripFoldMotion.gather()
            StripHold.install(for: self)
        }
        withAnimation(StripFoldRule.spring) { foldsStrip = folds }
        if !folds, moves { StripFoldMotion.spread() }
    }

    /// The accessory's holder transparent at once, so the copy can melt straight away (C82). `switchingOff`: the
    /// accessory itself is switched off too (always when it has no holder to hide it by).
    private func hideAccessoryAtOnce(switchingOff: Bool = true) {
        let holder = UIKitTabBar.accessoryHolderNow()
        holder?.alpha = 0
        hiddenAccessory = holder
        if switchingOff || holder == nil { withTransaction(\.disablesAnimations, true) { hidesAccessory = true } }
        duoLog.debug("duo accessory \(switchingOff || holder == nil ? "off" : "out of sight")\(holder == nil ? "" : " (hidden at once)")")
    }

    /// `-UITestFoldEarlyOff` (debug, for a film beside the default): the accessory switched off as the drop sets
    /// off, as before C104.
    private static let switchesOffEarly: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-UITestFoldEarlyOff")
        #else
        false
        #endif
    }()

    /// The accessory's holder back to full alpha, before the accessory is switched on again (it may be the
    /// same view).
    private func restoreAccessory() {
        hiddenAccessory?.alpha = 1
        hiddenAccessory = nil
    }

    /// One frame (at 60 Hz) for the copy to be drawn over the accessory before it goes.
    private static let copyFrame: Duration = .milliseconds(17)
}

/// One of the chrome's progress values moved evenly toward a target, frame by frame (C87): a new target turns
/// it round where it is, which SwiftUI's timing curves can't (they add up, and a reversal stalls).
@MainActor
final class ProgressDrive: NSObject {
    var apply: (CGFloat) -> Void = { _ in }
    private(set) var value: CGFloat = 0
    private var target: CGFloat = 0
    /// Progress per second.
    private var speed: CGFloat = 1
    private var arrive: (() -> Void)?
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    /// The longest time one frame counts for.
    static let longestStep: CFTimeInterval = 1.0 / 30

    /// To `value` now, with no animation.
    func jump(to newValue: CGFloat) {
        stop()
        value = newValue
        withTransaction(\.disablesAnimations, true) { apply(newValue) }
    }

    /// Stops and takes `newValue` as where it is (the caller sets the shown value itself).
    func sync(_ newValue: CGFloat) {
        stop()
        value = newValue
    }

    /// Moves to `target` from where it is, `arrive` once there (replacing any earlier).
    func run(to target: CGFloat, speed: CGFloat, arrive: @escaping () -> Void) {
        self.target = target
        self.speed = speed
        self.arrive = arrive
        guard value != target else {
            stop()
            arrive()
            return
        }
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        last = nil
        arrive = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        // C103: a late frame moves it no further than a thirtieth of a second's way. The fold's first frames are
        // costly (the system's accessory going relays every page out; filmed on the cover display: frames 0.20 and
        // 0.15 s apart as the fold began under a slow finger), and on the clock the drop skipped its run along the
        // foot of the page: the capsule was a dot in the strip one frame on.
        let step = CGFloat(min(now - (last ?? link.timestamp), Self.longestStep)) * speed
        last = now
        if abs(target - value) <= step {
            value = target
        } else {
            value += target > value ? step : -step
        }
        apply(value)
        guard value == target else { return }
        let done = arrive
        stop()
        done?()
    }
}

/// Portrait's water drop (C30 bug 19): where the glass is at a point `t` of the fold, from the accessory's
/// capsule (0) to the circle above the rail (1). Three legs on one even clock:
/// 1. **Run** (to `turn`): the capsule gathers into a drop, wider than tall as it moves, and runs right
///    along the page's foot to below the circle's place, speeding up.
/// 2. **Rise** (to `landing`): it rises up the strip, taller than wide as it goes, slowing into its place.
/// 3. **Settle**: it lands round and jiggles, a damped squash and stretch, as a drop settling.
/// The unfold runs legs 2 and 1 backwards, from `landing` to 0.
nonisolated enum DuoDrop {
    // C82 (the owner: "needs to feel faster"): 0.7 s, from 0.9 (0.22, 0.26, 0.42); the unfold 0.4 s, from 0.48.
    static let runTime: Double = 0.18
    static let riseTime: Double = 0.22
    static let settleTime: Double = 0.30
    static let foldDuration = runTime + riseTime + settleTime
    static let unfoldDuration = runTime + riseTime
    /// Where the run ends and the rise starts, and where the rise ends, on the 0...1 clock.
    static let turn = CGFloat(runTime / foldDuration)
    static let landing = CGFloat((runTime + riseTime) / foldDuration)
    /// The progress per second, folding and unfolding (C87: driven evenly, frame by frame).
    static let foldSpeed = CGFloat(1 / foldDuration)
    static let unfoldSpeed = landing / CGFloat(unfoldDuration)

    /// Where an unfold starts from `t` (C87): from the circle at rest, the landing (the same round circle in
    /// the same place: the jiggle isn't played backwards); from anywhere else, where the drop is, so a fold
    /// turned round mid-way never jumps.
    static func unfoldStart(from t: CGFloat) -> CGFloat { t >= 1 ? landing : t }

    /// The drop's stretch while it runs (wide) and rises (tall), and the jiggle's size, as shares of the circle.
    static let stretch: CGFloat = 0.28
    static let jiggle: CGFloat = 0.18

    /// The glass's frame at `t`; `circle` is where it lands.
    static func frame(at t: CGFloat, capsule: CGRect, circle: CGRect) -> CGRect {
        let d = circle.width
        let t = min(max(t, 0), 1)
        if t < turn {
            // The run: the capsule's shape gives way to a wide drop, its centre moving right at the capsule's height.
            let e = easeIn(t / turn)
            let width = lerp(capsule.width, d * (1 + stretch), e)
            let height = lerp(capsule.height, d * (1 - stretch * 0.7), e)
            let x = lerp(capsule.midX, circle.midX, e)
            return centred(x: x, y: capsule.midY, width: width, height: height)
        }
        if t < landing {
            // The rise: wide turns tall early on, then round as it slows into place.
            let u = (t - turn) / (landing - turn)
            let e = easeOut(u)
            let tall = ramp(u, 0, 0.3) - ramp(u, 0.55, 1)
            let wide = 1 - ramp(u, 0, 0.3)
            let width = d * (1 + stretch * wide - stretch * 0.7 * tall)
            let height = d * (1 - stretch * 0.7 * wide + stretch * tall)
            return centred(x: circle.midX, y: lerp(capsule.midY, circle.midY, e), width: width, height: height)
        }
        // The settle: still moving up, it stretches, then squashes, smaller each time, and is round at the end.
        let u = (t - landing) / (1 - landing)
        let wobble = jiggle * exp(-3 * u) * sin(3 * .pi * u)
        return centred(x: circle.midX, y: circle.midY, width: d * (1 - wobble * 0.8), height: d * (1 + wobble))
    }

    /// How much of the capsule's look (the title and the buttons) is left at `t`: gone in the run. C87: it
    /// also rides along with the drop (`capsuleRide`), so it slides into it rather than only fading.
    static func capsuleOpacity(at t: CGFloat) -> CGFloat { 1 - ramp(t, 0, turn * 0.8) }

    /// How far the capsule's look follows the drop's middle as it runs (a share of the drop's move).
    static let capsuleRide: CGFloat = 0.5

    /// How far the cover has gone from its place in the capsule to the drop's middle: there by the turn.
    static func artProgress(at t: CGFloat) -> CGFloat { easeInOut(min(max(t / turn, 0), 1)) }

    private static func centred(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
    }

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
    static func ramp(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(max((t - start) / (end - start), 0), 1)
    }
    private static func easeIn(_ t: CGFloat) -> CGFloat { t * t }
    private static func easeOut(_ t: CGFloat) -> CGFloat { 1 - (1 - t) * (1 - t) }
    static func easeInOut(_ t: CGFloat) -> CGFloat { t < 0.5 ? 2 * t * t : 1 - 2 * (1 - t) * (1 - t) }
}

/// The circle parked under the rail (C87): it slides down from its place behind the rail's top tab, clipped at
/// the rail's glass, so it goes under the tabs rather than fading.
nonisolated enum DuoPark {
    /// The slide down or back up.
    static let duration: Double = 0.4

    /// How far down the drop is drawn at park progress `p` and drop progress `t`: all of `travel` once the drop
    /// is in the strip (from the landing on), none while it runs along the page's foot, so an unfold from the
    /// parked circle goes on down under the rail and comes out at the foot.
    static func offset(progress p: CGFloat, at t: CGFloat, travel: CGFloat) -> CGFloat {
        travel * DuoDrop.easeInOut(min(max(p, 0), 1)) * DuoDrop.ramp(t, DuoDrop.turn, DuoDrop.landing)
    }
}

/// Where the circle goes when something stands over its place (C104, D280 (9); the owner: "the app decides where it
/// goes"). Its place at rest is above the rail's top tab. The rules, in order:
/// 1. **The keyboard** up over it: the circle rises to `keyboardGap` above the keyboard's top edge.
/// 2. **The strip's own things above it** (the page's buttons there, and the system's clock, camera and Wi-Fi at the
///    strip's top): it keeps `clearance` below the lowest of them. If its place, at rest or raised by the keyboard,
///    would run into them, it moves down into the middle of the room between them and the rail (or the keyboard),
///    with at least `squeezeGap` on each side: it never stands over an app control or the tabs (D273) (C107).
/// 3. C107 (the owner, 1.1.1 (8): "in the artists page the circle seems to get covered by the tabs bar"): C104 sent
///    the circle away under the rail when there was no room, which looks like the tab bar covering it. It never goes
///    under the rail now: with no room left even in the middle (the playlist's Select mode, five buttons), it fades
///    out where it is (`away`), and back in when there is room. (Standing beside the strip was tried: it covered
///    the rows' own buttons.)
/// A held tab's lens lifts it further (`RailClearance`). What covers the whole app (a sheet, an alert, a menu,
/// Settings and the pages over the tabs, now playing, the system's own overlays) covers the circle with the rail
/// and the tabs: it stays where it is under them.
nonisolated enum DuoCirclePlace {
    enum Answer: Equatable {
        case at(CGRect)
        /// No room in the strip, even squeezed: it fades out where it is (C107).
        case away
    }

    static let keyboardGap: CGFloat = 12
    static let clearance: CGFloat = 8
    /// The least room kept above and below the circle when it moves down into a short gap (C107).
    static let squeezeGap: CGFloat = 4
    /// The system's clock, camera and Wi-Fi take the strip's top (measured on the cover display: about 150 pt).
    static let systemFoot: CGFloat = 150

    /// `rest`: the circle above the rail's top tab. `keyboardTop`: the keyboard's top edge in the window, nil with
    /// none. `ceiling`: the foot of the lowest thing above the circle in the strip (`ceiling(stripFoot:window:)`).
    /// `railGlassTop`: the top of the rail's glass under it (nil: taken as 10 pt below the place at rest).
    static func resolve(rest: CGRect, keyboardTop: CGFloat?, ceiling: CGFloat, railGlassTop: CGFloat? = nil) -> Answer {
        var place = rest
        // The top of what stands under the circle: the rail's glass, or the keyboard if it is higher.
        var base = railGlassTop ?? rest.maxY + 10
        if let keyboardTop, keyboardTop - keyboardGap < rest.maxY {
            place = rest.offsetBy(dx: 0, dy: keyboardTop - keyboardGap - rest.maxY)
            base = min(base, keyboardTop)
        }
        if place.minY >= ceiling + clearance { return .at(place) }
        // Too high: down into the middle of the room between the strip's things and what is under it.
        if base - ceiling >= place.height + 2 * squeezeGap {
            let y = ((ceiling + base - place.height) / 2).rounded()
            return .at(CGRect(x: place.minX, y: y, width: place.width, height: place.height))
        }
        return .away
    }

    /// The foot of the lowest thing above the circle in the strip: the page's buttons there (`stripFoot`, nil with
    /// none), or, with none on the display upright, the system's clock.
    /// None on a short strip (the cover display turned, 466 pt: it folds into the small capsule there, not the
    /// circle; only a debug stand-in shows a circle on it, hard under the toolbar's buttons).
    static func ceiling(stripFoot: CGFloat?, window: CGSize) -> CGFloat {
        guard window.height >= tallStrip else { return 0 }
        if let stripFoot { return stripFoot }
        return window.height > window.width ? systemFoot : 0
    }

    /// Both displays' strips upright are taller than this (678 and 669 pt).
    static let tallStrip: CGFloat = 600

    /// A rail's top tab read from UIKit counts only if it stands inside this window, in its strip (C104, D280 (8): a
    /// frame read during another layout put the circle in the middle of a page).
    static func isValid(railTop: CGRect, window: CGSize, strip: CGFloat) -> Bool {
        railTop.width > 1 && railTop.height > 1 && strip >= 30
            && railTop.midX > window.width - strip && railTop.maxX <= window.width + 0.5
            && railTop.minY > 0 && railTop.maxY <= window.height + 0.5
    }
}

/// How far the circle rises while a tab in the rail is held (C92, D273, the owner: "the enlarged tab and the circle
/// never overlap"). The system's press lens grows the held tab (and lets it slide along the rail), up into the
/// circle 12 pt above the top tab. Rather than guess its size, `RailPress` reads the top of what the rail draws on
/// every frame of the press and the circle keeps `clearance` above it, so it rises with the lens on the system's
/// own spring and comes back down with it. At rest the rail's glass is 10 pt below the circle: no lift.
nonisolated enum RailClearance {
    /// The least room kept between the circle and what the rail draws.
    static let clearance: CGFloat = 8

    /// How far up the circle (at rest at `circle`, drawn `scale` times its size about its middle) is drawn while the
    /// rail reaches up to `reach` (window y).
    static func lift(circle: CGRect, scale: CGFloat = 1, reach: CGFloat?) -> CGFloat {
        guard let reach else { return 0 }
        return max(0, circle.midY + circle.height * scale / 2 + clearance - reach)
    }
}

/// The circle and its open row drawn 5 % bigger while held open (C92, the owner): scaled about the circle's middle,
/// on the controls' own springs (out and in); with Reduce Motion the size changes with no animation.
private struct HeldGrowth: ViewModifier {
    let scale: CGFloat
    let centre: CGPoint
    let window: CGSize
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let anchor = UnitPoint(x: window.width > 0 ? centre.x / window.width : 0.5, y: window.height > 0 ? centre.y / window.height : 0.5)
        // Only the scale takes this animation (the row's own opening keeps its transaction).
        content.animation(reduceMotion ? nil : scale > 1 ? DuoChrome.controlsOut : DuoChrome.controlsIn) {
            $0.scaleEffect(scale, anchor: anchor)
        }
    }
}

/// Follows a finger held on the rail while the circle is out (C92). On the cover display the rail is drawn in the
/// toolbar's strip (`_UITabBarExpansionPlatterContainer`, not under the tab bar): measured on iOS 27.2, a held tab
/// expands it, labels and all, its glass (`_UITabBarItemPlatterView`) rising 33 pt on the system's spring, into
/// the circle 12 pt above it. A press recognised on the window, only for touches on the rail, alongside everything
/// else (it cancels and delays nothing), reads the top of the rail's glass and tab buttons as drawn (their
/// presentation layers) on each frame into `DuoChrome.railReach`, until the rail has settled back after the lift.
@MainActor
final class RailPress: NSObject, UIGestureRecognizerDelegate {
    private static let shared = RailPress()
    private weak var chrome: DuoChrome?
    private weak var recognizer: UILongPressGestureRecognizer?
    private var link: CADisplayLink?
    private var isHeld = false
    /// The rail's top at the press's start, before it grew.
    private var restReach: CGFloat?
    /// Frames in a row with the rail back at its rest since the finger lifted.
    private var clearFrames = 0

    static func install(for chrome: DuoChrome) {
        shared.chrome = chrome
        guard let window = UIKitTabBar.controller?.view.window, shared.recognizer?.view !== window else { return }
        let recognizer = UILongPressGestureRecognizer(target: shared, action: #selector(pressed))
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = shared
        window.addGestureRecognizer(recognizer)
        shared.recognizer = recognizer
    }

    /// Only a touch on the rail (the strip from just above its top tab down), while the circle is out.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let chrome, chrome.hasRail, chrome.stage != .none, let window = gestureRecognizer.view as? UIWindow,
              let rail = UIKitTabBar.railTopButtonFrame() else { return false }
        let point = touch.location(in: window)
        return StripFoldMotion.stripRect(in: window).contains(point) && point.y >= rail.minY - 8
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isHeld = true
            clearFrames = 0
            guard link == nil else { return }
            restReach = recognizer.view.flatMap { $0 as? UIWindow }.flatMap(Self.reach(in:))
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        case .ended, .cancelled, .failed:
            isHeld = false
        default:
            break
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let chrome, chrome.hasRail, chrome.stage != .none, let window = UIKitTabBar.controller?.view.window
        else { return stop() }
        let reach = Self.reach(in: window)
        if chrome.railReach != reach { chrome.railReach = reach }
        guard !isHeld else { return }
        // Let go: kept until the rail has shrunk back to where it was and stayed there a few frames.
        let isBack = reach.map { $0 >= (restReach ?? $0) - 1 } ?? true
        clearFrames = isBack ? clearFrames + 1 : 0
        if clearFrames >= 6 { stop() }
    }

    private func stop() {
        link?.invalidate()
        link = nil
        isHeld = false
        restReach = nil
        if chrome?.railReach != nil { chrome?.railReach = nil }
    }

    /// The top of the rail's glass and its tab buttons as drawn now, in the window (only what stands in the
    /// strip: the half's own tab bar beside the player isn't the rail).
    static func reach(in window: UIWindow) -> CGFloat? {
        let strip = StripFoldMotion.stripRect(in: window)
        guard strip.width > 1 else { return nil }
        let windowLayer = window.layer.presentation() ?? window.layer
        var top: CGFloat?
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let name = String(describing: type(of: view))
            if name == "_UITabBarItemPlatterView" || name == "_UITabButton" || name.contains("LiquidLens") {
                let layer = view.layer.presentation() ?? view.layer
                let frame = layer.convert(layer.bounds, to: windowLayer)
                if frame.height > 1, strip.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    top = min(top ?? .infinity, frame.minY)
                }
            }
            view.subviews.forEach(visit)
        }
        visit(window)
        return top
    }
}

extension View {
    /// Reports the pages' vertical scrolling to `DuoChrome`, on the Duo's cover display only.
    func foldsPlayerBarOnScroll() -> some View {
        modifier(FoldsPlayerBarOnScroll())
    }
}

private struct FoldsPlayerBarOnScroll: ViewModifier {
    @Environment(DuoChrome.self) private var chrome
    @Environment(\.sideInsets) private var sideInsets

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: CGFloat.self) { geometry in
            // A page too short to scroll counts as at its top; so does a sideways row.
            guard geometry.contentSize.height > geometry.containerSize.height + 1 else { return 0 }
            return max(geometry.contentOffset.y + geometry.contentInsets.top, 0)
        } action: { _, offset in
            // Without the rail (the inner display) only kept: the rail's return folds from it (C87).
            chrome.pageMoved(to: offset, hasRail: sideInsets.hasRail)
        }
    }
}

/// What the mini-player folds into: in portrait the cover as a glass circle centred on the side rail, in
/// landscape a small capsule in the pane's foot; and, while it melts, the glass on its way there from the
/// system's capsule. In landscape a tap brings the full mini-player back (D78); in portrait a tap opens now
/// playing and a long press opens the circle's controls (C82, C87).
///
/// The melt is one piece of glass whose frame, corners and place animate from the accessory's capsule to
/// the circle (the cover moving and growing from its place in the capsule to the circle's middle, the
/// title and buttons riding along and fading out early), and back. (A `glassEffectID` morph between two views
/// was tried first: the capsule faded where it was and the circle appeared at the end, `docs/log/C26.md`.) In
/// portrait it goes the water drop's way (`DuoDrop`, C30 bug 19).
struct DuoFoldedPlayerBar: View {
    @Environment(PlayerModel.self) private var player
    @Environment(DuoChrome.self) private var chrome
    @Environment(\.sideInsets) private var sideInsets
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Now playing's open and close, which grows out of the circle (C82).
    @Environment(PlayerOpening.self) private var nowPlaying: PlayerOpening?
    /// Now playing is beside the app (C30 bug 17). (Settings covers it, being pushed over the tabs, C78.)
    var isHidden = false

    private var isLandscape: Bool { verticalSizeClass == .compact }

    /// The gap between the circle and the rail's top tab button (C30 bug 20: it was 10, which with the
    /// button's own room above its icon left the cover 31 pt above the first tab's icon, more than the 23 pt
    /// between the tabs' icons). The rail's glass starts 2 pt above its top button (measured on the inner
    /// display), so the circle stood 4 pt clear of the rail's glass rather than 8. C82 (the owner: "a little
    /// further from the tabs"): 12, the smaller circle 10 pt clear of the rail's glass.
    static let railGap: CGFloat = 12
    /// C82 (the owner: "the outer glass circle about the same size as the art is now"): 44, from 56, and the
    /// cover in it 32, from 44, which keeps the 6 pt ring of glass round it.
    static let circleSize: CGFloat = 44
    static let artSize: CGFloat = DuoCircleControlsLayout.artSize
    private static let compactSize = CGSize(width: 240, height: 48)
    /// The rail's glass starts this far above its top tab button: where the parked circle goes under it.
    private static let railGlassAbove: CGFloat = 2

    /// The side rail's top tab button, in the window (C26, D104: the circle was centred on the whole strip,
    /// 6 pt off the icons). Read from the rail, whichever tabs it has (C30 bug 20).
    @State private var rail: CGRect?
    /// The window `rail` was read in (C104): another window's rail isn't this one's.
    @State private var railWindow: CGSize = .zero
    /// Readings in a row that found the rail still on its way somewhere (C104).
    @State private var railBusy = 0
    /// The strip's lowest button as last read, taken once two readings agree (C104).
    @State private var stripFootSeen: CGFloat?
    /// Prepared as the press on the circle starts, so the controls' tap comes with them (C87).
    @State private var haptic = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        GeometryReader { proxy in
            let window = proxy.size
            ZStack(alignment: .topLeading) {
                Color.clear
                if !isHidden, sideInsets.hasRail, chrome.stage != .none, let song = player.currentSong {
                    if isLandscape {
                        compactGlass(song, window: window)
                    } else {
                        portrait(song, window: window)
                    }
                }
            }
            .frame(width: window.width, height: window.height)
            // C103: another window size (the display turned, or the other display) has the rail elsewhere: read
            // again once it's laid out. (The rail's insets can be the same on both, so nothing else asked; filmed
            // on the turned cover display, the circle stood where the upright rail's top had been.)
            .task(id: window) {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { readRail() }
            }
            // Where now playing grows from and goes back into while the circle stands in for the
            // mini-player (C82).
            .onChange(of: playerSource(in: window), initial: true) { _, circle in
                nowPlaying?.foldedCircle = circle.map { ($0, Self.artFrame(in: $0)) }
            }
            // C104 (D280 (9)), C107: no room for the circle clear of what stands over its place: it fades out.
            .onChange(of: hasNoRoom(in: window), initial: true) { _, none in
                chrome.setCovered(none)
            }
        }
        .ignoresSafeArea()
        .onChange(of: chrome.stage, initial: true) {
            readRail()
            // The rail's presses are followed while the circle is out (C92).
            if chrome.stage != .none { RailPress.install(for: chrome) }
        }
        // C104 (D280 (8), the owner: the circle is sometimes in the wrong place after the app is reopened). Its place
        // came from one reading of the rail, taken at a change of the fold or the insets or 0.35 s after a change of
        // the window's size; iOS's snapshot passes in the background are such changes (logged: 669 x 951 for a window
        // of 678 x 466, then back), a reading during one stayed until the next, and one taken with split view open
        // finds no rail and keeps the last. Now the place is checked on every return to the app, and twice a second
        // while the circle is out, against the rail standing still in this window; a circle found off it slides there.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { @MainActor in
                for wait in [0, 350, 650] {
                    try? await Task.sleep(for: .milliseconds(wait))
                    readRail()
                }
            }
        }
        .task(id: chrome.stage == .folded && !isHidden) {
            guard chrome.stage == .folded, !isHidden else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { continue }
                readRail()
                readStrip()
            }
        }
        // The keyboard over the circle's strip (C104, D280 (9)): its top edge in the window, with its own slide.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            keyboardMoved(to: note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardMoved(to: nil)
        }
        .onChange(of: isLandscape, initial: true) { _, landscape in chrome.isUpright = !landscape }
        .onChange(of: sideInsets) { readRail() }
        // C87: the rail gone (the Duo opened) or back (closed again). Its frame is read afresh once laid out,
        // and the fold follows the page from where it is then.
        .onChange(of: sideInsets.hasRail, initial: true) { old, has in
            chrome.hasRail = has
            if old != has { rail = nil }
        }
        .task(id: sideInsets.hasRail) { await railBack() }
        // The player opening, or Settings or the split covering the circle, closes its buttons.
        .onChange(of: nowPlaying?.isPresented == true || isHidden) { _, covered in
            if covered { chrome.hideControls() }
        }
        // Now playing over a parked circle: it is back in its place when the player closes into it.
        .onChange(of: nowPlaying?.isPresented == true) { _, open in
            if open { chrome.unparkAtOnce() }
        }
        #if DEBUG
        .task { await flipRailIfAsked() }
        #endif
        .onDisappear { nowPlaying?.foldedCircle = nil }
    }

    /// After the rail comes back, once it's laid out: its frame, then the fold from where the page is.
    private func railBack() async {
        guard sideInsets.hasRail else { return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, sideInsets.hasRail else { return }
        readRail()
        chrome.railReturned()
    }

    #if DEBUG
    /// `-UITestRailFlip` (C87): once the circle has landed, the rail goes (as the Duo opening moves the app to
    /// the inner display) and comes back 1.5 s later, with what `MainTabView` does on each change; the page
    /// isn't moved. (The simulator's posture changes only by DeviceHub's buttons.)
    private func flipRailIfAsked() async {
        guard ProcessInfo.processInfo.arguments.contains("-UITestRailFlip") else { return }
        while !(chrome.stage == .folded && chrome.dropProgress >= 1) {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .seconds(2))
        duoLog.debug("UITestRailFlip: away")
        chrome.hasRail = false
        chrome.reset()
        rail = nil
        try? await Task.sleep(for: .milliseconds(1500))
        duoLog.debug("UITestRailFlip: back")
        chrome.hasRail = true
        chrome.reset()
        await railBack()
    }
    #endif

    /// Portrait: the drop and the circle, and the circle's controls. C92 (D273): no catcher over the window any
    /// more (it took the first scroll for itself, so the page didn't move): the controls stay open after one is
    /// used, and close as the page starts to scroll (`DuoChrome.scrolled`, the same touch scrolling it) or on a
    /// swipe back toward the circle. While a tab in the rail is held, the circle keeps clear of what the rail
    /// draws (the system's press lens grows the tab up into it): it rises out of the way and comes back down.
    @ViewBuilder
    private func portrait(_ song: Song, window: CGSize) -> some View {
        // C104, C107: where the rules put it (raised clear of the keyboard, or down into a short gap), or its place at
        // rest while it has faded out for want of room.
        let atRest = placed(in: window) ?? circleFrame(in: window)
        // C92: held open, the circle and its row are drawn 5 % bigger (about the circle's middle), so what it keeps
        // clear of is measured from the grown circle.
        let held = chrome.showsControls ? DuoCircleControlsLayout.heldScale : 1
        let isAway = chrome.circleParked
        let lift = isAway || chrome.parkProgress > 0
            ? 0 : RailClearance.lift(circle: atRest, scale: held, reach: chrome.railReach)
        let circle = atRest.offsetBy(dx: 0, dy: -lift)
        let grow = HeldGrowth(scale: held, centre: CGPoint(x: circle.midX, y: circle.midY), window: window, reduceMotion: reduceMotion)
        let row = DuoCircleControlsLayout.row(circle: circle, window: window)
        let railTop = (rail(in: window)?.minY ?? circleFrame(in: window).maxY + Self.railGap) - Self.railGlassAbove
        DropGlass(
            t: chrome.dropProgress,
            c: chrome.showsControls ? 1 : 0,
            park: chrome.parkProgress,
            capsule: capsuleFrame(in: window),
            circle: circle,
            row: row,
            parkTravel: railTop - circle.minY,
            parkHole: parkHole(window: window, railTop: railTop),
            coverArt: song.coverArt,
            isFolded: chrome.stage == .folded,
            isParked: isAway,
            hidesArt: nowPlaying?.isPresented == true,
            tap: tapCircle,
            press: pressCircle,
            pressing: { if $0 { haptic.prepare() } },
            swipedBack: { chrome.hideControls() },
            open: openPlayer
        )
        // Reduce Motion: the parked circle fades rather than slides (C87). With no room, it fades out (C107).
        .opacity((reduceMotion && isAway) || chrome.isCovered ? 0 : 1)
        .allowsHitTesting(!chrome.isCovered)
        // VoiceOver: a double tap opens now playing; the buttons are the circle's actions.
        .accessibilityAction(named: "Previous") { player.skipPrevious() }
        .accessibilityAction(named: player.isPlaying ? "Pause" : "Play") { player.playOrPause() }
        .accessibilityAction(named: "Next") { player.skipNext() }
        .modifier(grow)
        // (Seen only with Reduce Motion: otherwise the copy comes and goes with animations off, over the
        // system's own capsule.)
        .transition(.opacity)
        if chrome.stage == .folded {
            CircleControls(c: chrome.showsControls ? 1 : 0, circle: circle, row: row, isShown: chrome.showsControls) {
                chrome.hideControls()
            }
            .modifier(grow)
        }
    }

    /// While the controls are out, a tap on the circle's glass (its art) closes them; else it opens now playing.
    private func tapCircle() {
        if chrome.showsControls { chrome.hideControls() } else { openPlayer() }
    }

    /// The long press opens the controls, or closes them if they are out (from wherever they are).
    private func pressCircle() {
        if chrome.showsControls {
            chrome.hideControls()
            return
        }
        haptic.impactOccurred()
        chrome.showControls()
    }

    /// Now playing grows from the circle at rest: with the controls out, the art comes back first (C87).
    private func openPlayer() {
        chrome.hideControls { nowPlaying?.open() }
    }

    /// Where the parked circle is hidden: the strip from the rail's glass down (C87). Null when not parked.
    private func parkHole(window: CGSize, railTop: CGFloat) -> CGRect {
        guard chrome.parkProgress > 0, sideInsets.trailing > 1 else { return .null }
        return CGRect(x: window.width - sideInsets.trailing, y: railTop, width: sideInsets.trailing, height: window.height - railTop)
    }

    /// The circle, while it is at rest in portrait and showing.
    private func playerSource(in window: CGSize) -> CGRect? {
        guard !isHidden, !isLandscape, sideInsets.hasRail, chrome.stage == .folded, !chrome.circleParked,
              !chrome.isCovered, chrome.parkProgress == 0 else { return nil }
        return placed(in: window)
    }

    /// Where the rules put the circle (C104, `DuoCirclePlace`); nil if they leave it no room.
    private func placed(in window: CGSize) -> CGRect? {
        // (On a page that folds its strip's buttons itself, D271, they are the page's business.)
        let foot = chrome.hasStripGroup ? nil : chrome.stripFoot
        let answer = DuoCirclePlace.resolve(
            rest: circleFrame(in: window), keyboardTop: chrome.keyboardTop,
            ceiling: DuoCirclePlace.ceiling(stripFoot: foot, window: window),
            // C107: the rail's glass under it, so a short gap above the rail can still hold it.
            railGlassTop: rail(in: window).map { $0.minY - Self.railGlassAbove }
        )
        if case .at(let place) = answer { return place }
        return nil
    }

    /// The circle is out upright and the rules leave it no room.
    private func hasNoRoom(in window: CGSize) -> Bool {
        guard !isLandscape, sideInsets.hasRail, chrome.stage == .folded else { return false }
        return placed(in: window) == nil
    }

    /// The rail's top tab, if it was read in this window.
    private func rail(in window: CGSize) -> CGRect? {
        railWindow == window ? rail : nil
    }

    /// The keyboard's frame at the end of its move (in the screen's space), or nil as it goes: its top edge in the
    /// window if it stands over the strip's foot.
    private func keyboardMoved(to frame: CGRect?) {
        var top: CGFloat?
        if let frame, let window = UIKitTabBar.controller?.view.window {
            let inWindow = window.convert(frame, from: window.screen.coordinateSpace)
            if inWindow.height > 1, inWindow.minY < window.bounds.maxY - 1, inWindow.maxX > window.bounds.maxX - 1 { top = inWindow.minY }
        }
        guard top != chrome.keyboardTop else { return }
        if top != nil { chrome.hideControls() }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0)) { chrome.keyboardTop = top }
    }

    /// The strip's lowest button, taken once two readings in a row agree (a page's buttons on their way in or out
    /// aren't where they will stand).
    private func readStrip() {
        guard let window = UIKitTabBar.controller?.view.window else { return }
        let foot = StripFoldMotion.lowestButtonFoot(in: window)
        defer { stripFootSeen = foot }
        guard foot == stripFootSeen, foot != chrome.stripFoot else { return }
        chrome.stripFoot = foot
    }

    /// The cover in the circle, in the window.
    static func artFrame(in circle: CGRect) -> CGRect {
        circle.insetBy(dx: (circle.width - artSize) / 2, dy: (circle.height - artSize) / 2)
    }

    /// Reads the rail's top tab where it stands now, if it stands still in this window (C104): not in the
    /// background (iOS's snapshot passes lay the window out at other sizes), not while it is on its way somewhere
    /// (a held tab, the train's landing, the tabs aside under Settings; after three such readings it's taken as it
    /// is), and not from outside the window's strip. A circle that is out and found off its place slides there.
    private func readRail() {
        guard sideInsets.hasRail, !isLandscape, UIApplication.shared.applicationState != .background, chrome.railReach == nil,
              let window = UIKitTabBar.controller?.view.window, let frame = UIKitTabBar.railTopButtonFrame() else { return }
        let size = window.bounds.size
        guard DuoCirclePlace.isValid(railTop: frame, window: size, strip: sideInsets.trailing) else { return }
        guard UIKitTabBar.railIsAtRest() || railBusy >= 2 else {
            railBusy += 1
            return
        }
        railBusy = 0
        guard frame != rail || size != railWindow else { return }
        duoLog.debug("duo rail top at \(String(describing: frame))")
        let slides = chrome.stage == .folded && rail != nil && railWindow == size && !isHidden && !reduceMotion
        withAnimation(slides ? .spring(duration: 0.3, bounce: 0) : nil) {
            rail = frame
            railWindow = size
        }
    }

    /// The system accessory's capsule, where the copy starts.
    private func capsuleFrame(in window: CGSize) -> CGRect {
        chrome.accessoryFrame.width > 1 ? chrome.accessoryFrame : circleFrame(in: window)
    }

    /// Portrait's circle: centred on the rail, just above its top tab. Until the rail has been read, the
    /// middle of the strip.
    private func circleFrame(in window: CGSize) -> CGRect {
        let size = Self.circleSize
        if let rail = rail(in: window) {
            let centre = CGPoint(x: rail.midX, y: rail.minY - Self.railGap - size / 2)
            return CGRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
        }
        // C104: not read in this window yet (split view was open, the rail away): where a close beside the app flies
        // the cover to (the circle last seen here, or the rail's top tab as the open found it), so the circle shows
        // where the cover landed.
        if let known = DuoSplitChrome.circlePlace(lastSeen: nowPlaying?.lastCircle), known.width > 1,
           UIKitTabBar.controller?.view.window?.bounds.size == window {
            return known
        }
        let centre = CGPoint(x: window.width - sideInsets.trailing / 2, y: window.height / 2)
        return CGRect(x: centre.x - size / 2, y: centre.y - size / 2, width: size, height: size)
    }

    /// Landscape's small capsule in the pane's foot.
    private func compactFrame(in window: CGSize) -> CGRect {
        let pane = window.width - sideInsets.leading - sideInsets.trailing
        let size = Self.compactSize
        return CGRect(
            x: sideInsets.leading + (pane - size.width) / 2,
            y: window.height - 24 - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// Landscape: C26's melt, straight from the capsule to the small capsule and back.
    private func compactGlass(_ song: Song, window: CGSize) -> some View {
        let isFolded = chrome.stage == .folded
        let capsule = chrome.accessoryFrame.width > 1 ? chrome.accessoryFrame : compactFrame(in: window)
        let folded = compactFrame(in: window)
        let frame = isFolded ? folded : capsule
        let radius = frame.height / 2
        return Button {
            chrome.unfold()
        } label: {
            ZStack(alignment: .topLeading) {
                // The full mini-player's title and buttons, at the capsule's size, fading out first.
                if !isFolded {
                    PlayerBar(hidesArt: true) {}
                        .frame(width: capsule.width, height: capsule.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
                PlayerBar(forcesInline: true) { chrome.unfold() }
                    .frame(width: folded.width, height: folded.height)
                    .opacity(isFolded ? 1 : 0)
                    .animation(isFolded ? .easeIn(duration: 0.2).delay(0.2) : .easeOut(duration: 0.12), value: isFolded)
                    .accessibilityHidden(!isFolded)
            }
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: radius))
            .appGlass(in: .rect(cornerRadius: radius), interactive: isFolded)
        }
        .buttonStyle(.plain)
        .disabled(!isFolded)
        .position(x: frame.midX, y: frame.midY)
        .animation(DuoChrome.melt, value: chrome.stage)
        .modifier(FoldedIdentity(isFolded: isFolded, isLandscape: true))
        // (Seen only with Reduce Motion, as portrait's.)
        .transition(.opacity)
    }
}

/// Portrait's glass at a point of the water drop (`DuoDrop`, `t`), of the controls' opening (`c`, C87: the glass
/// widens to the left out of the circle as the art rides its leading edge), and of the park under the rail
/// (`park`, C87). `t` and `park` are driven frame by frame; `c` springs.
private struct DropGlass: View, Animatable {
    var t: CGFloat
    var c: CGFloat
    let park: CGFloat
    let capsule: CGRect
    let circle: CGRect
    /// The controls' row at rest (`DuoCircleControlsLayout`).
    let row: CGRect
    let parkTravel: CGFloat
    /// Where the glass is hidden while parked (the strip under the rail's glass), in the window.
    let parkHole: CGRect
    let coverArt: String?
    let isFolded: Bool
    let isParked: Bool
    /// Now playing is up: its cover flew out of here (C82).
    let hidesArt: Bool
    let tap: () -> Void
    let press: () -> Void
    let pressing: (Bool) -> Void
    /// A swipe toward the circle on the open row (C92).
    let swipedBack: () -> Void
    let open: () -> Void

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(t, c) }
        set {
            t = newValue.first
            c = newValue.second
        }
    }

    var body: some View {
        let artSize = DuoCircleControlsLayout.artSize
        let base = DuoDrop.frame(at: t, capsule: capsule, circle: circle)
        let drop = base.offsetBy(dx: 0, dy: DuoPark.offset(progress: park, at: t, travel: parkTravel))
        // The controls: the glass grows to the left, its trailing edge the circle's.
        let growth = max(circle.minX - row.minX, 0) * c
        let frame = CGRect(x: drop.minX - growth, y: drop.minY, width: drop.width + growth, height: drop.height)
        let radius = min(frame.width, frame.height) / 2
        // The cover: from its place in the capsule (36 pt, 10 pt in) to the drop's middle, then with it; with the
        // controls out it keeps its place from the glass's leading edge, so it slides left as the glass widens.
        let art = DuoDrop.artProgress(at: t)
        let artCentre = CGPoint(x: DuoDrop.lerp(capsule.minX + 10 + 18, base.midX, art) - base.minX, y: frame.height / 2)
        let look = DuoDrop.capsuleOpacity(at: t)
        let ride = (base.midX - capsule.midX) * DuoDrop.capsuleRide
        return ZStack(alignment: .topLeading) {
            // The full mini-player's title and buttons, riding along with the drop as it gathers and fading out
            // in the run (and gone from the tree once faded: inside the circle's element they'd still be found).
            if look > 0 {
                PlayerBar(hidesArt: true) {}
                    .frame(width: capsule.width, height: capsule.height)
                    .offset(x: capsule.minX - frame.minX + ride, y: capsule.minY - frame.minY)
                    .opacity(look)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // (The capsule's art is 36 pt with 9 pt corners: so at the start, before the scale.)
            AlbumArtwork(coverArt: coverArt, size: artSize, cornerRadius: 0)
                .clipShape(.rect(cornerRadius: DuoDrop.lerp(9 * artSize / 36, artSize / 2, art)))
                .scaleEffect(DuoDrop.lerp(36 / artSize, 1, art))
                .position(artCentre)
                .opacity(hidesArt ? 0 : 1)
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(.rect(cornerRadius: radius))
        // C87: not the interactive glass, which holds its shape and what's in it while the finger is down (the
        // art was cut off and the row jumped open at the lift): the controls open under the held finger.
        .appGlass(in: .rect(cornerRadius: radius))
        // Parked: cut off at the rail's glass, so it goes down under the tabs.
        .clipShape(ParkClip(hole: parkHole.offsetBy(dx: -frame.minX, dy: -frame.minY)), style: FillStyle(eoFill: true))
        .contentShape(.rect(cornerRadius: radius))
        // C82: a tap opens now playing (it no longer unfolds the bar). C87: the press opens the controls in
        // 0.22 s (from 0.4), first in line (a touch let go sooner is the tap), the haptic prepared as it starts.
        .gesture(
            LongPressGesture(minimumDuration: DuoCircleControlsLayout.pressTime, maximumDistance: 12)
                .onEnded { _ in press() }
                .exclusively(before: TapGesture().onEnded { tap() })
        )
        .simultaneousGesture(LongPressGesture(minimumDuration: 0).onEnded { _ in pressing(true) })
        .simultaneousGesture(DuoCircleControlsLayout.swipeBack(isOn: c > 0.5, swipedBack))
        .allowsHitTesting(isFolded && !isParked && park < 0.01)
        .position(x: frame.midX, y: frame.midY)
        .modifier(FoldedIdentity(isFolded: isFolded, isLandscape: false, isParked: isParked, open: open))
    }
}

/// The glass's rectangle less the parked circle's hole (filled even-odd), in the glass's own space.
nonisolated private struct ParkClip: Shape {
    let hole: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if !hole.isNull, hole.width > 0, hole.height > 0 { path.addRect(hole) }
        return path
    }
}

/// What the UI tests and VoiceOver find: the circle, or the small capsule (C17).
private struct FoldedIdentity: ViewModifier {
    let isFolded: Bool
    let isLandscape: Bool
    var isParked = false
    var open: () -> Void = {}

    func body(content: Content) -> some View {
        if isLandscape {
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(isFolded ? "duoPlayerBarCompact" : "duoPlayerBarMelting")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Open Now Playing")
                .accessibilityAction { open() }
                // Parked under the rail (C87): out of sight and out of reach.
                .accessibilityIdentifier(isParked ? "duoPlayerBarParked" : isFolded ? "duoPlayerBarCircle" : "duoPlayerBarMelting")
        }
    }
}

// MARK: The circle's controls (C82, C87)

/// Where the circle's controls stand (C87, the owner: "attached to the icon and more appropriately sized to the
/// album art circle"; "the art moves to the LEFT and the controls get revealed"): one glass row the circle's
/// height, its trailing edge the circle's, grown out of the circle to the left. The art rides its leading edge
/// (6 pt in, as in the circle); Previous, Play/Pause and Next follow, 36 pt each, revealed as the art passes.
nonisolated enum DuoCircleControlsLayout {
    /// The press that opens them (C87: from 0.4 s, so the row is open about 0.5 s after the touch).
    static let pressTime: Double = 0.22
    static let artSize: CGFloat = 32
    static let buttonSize: CGFloat = 36
    /// The art's place from the glass's leading edge, and the room after the last button.
    static let inset: CGFloat = 6
    static let artGap: CGFloat = 2
    static let trailing: CGFloat = 4
    /// Kept clear of the window's leading edge.
    static let margin: CGFloat = 8
    static let width = inset + artSize + artGap + 3 * buttonSize + trailing

    /// How far a swipe toward the circle (to the right) goes before it closes the row (C92), and how much it may
    /// stray up or down.
    static let swipeBackDistance: CGFloat = 24

    /// Whether a drag of `translation` on the open row is a swipe back toward the circle.
    static func isSwipeBack(_ translation: CGSize) -> Bool {
        translation.width >= swipeBackDistance && abs(translation.height) < translation.width
    }

    /// The swipe back on the row's glass and buttons (C92): closes it as the drag passes `swipeBackDistance`.
    static func swipeBack(isOn: Bool, _ close: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in if isOn, isSwipeBack(value.translation) { close() } }
    }

    /// How much bigger the circle and its row are drawn while held open (C92, the owner).
    static let heldScale: CGFloat = 1.05

    /// `rect` drawn `scale` times its size about `centre` (the circle's middle).
    static func grown(_ rect: CGRect, scale: CGFloat, about centre: CGPoint) -> CGRect {
        CGRect(
            x: centre.x + (rect.minX - centre.x) * scale, y: centre.y + (rect.minY - centre.y) * scale,
            width: rect.width * scale, height: rect.height * scale
        )
    }

    /// The row at rest.
    static func row(circle: CGRect, window: CGSize) -> CGRect {
        let x = max(circle.maxX - width, margin)
        return CGRect(x: x, y: circle.minY, width: circle.maxX - x, height: circle.height)
    }

    /// The glass at `p` of its opening: the circle at 0, the row at 1 (past 1 with the spring's bounce).
    static func frame(at p: CGFloat, circle: CGRect, row: CGRect) -> CGRect {
        let x = DuoDrop.lerp(circle.minX, row.minX, p)
        return CGRect(x: x, y: circle.minY, width: circle.maxX - x, height: circle.height)
    }

    /// Button `index` (0 Previous, 1 Play/Pause, 2 Next) in the row at rest.
    static func button(_ index: Int, row: CGRect) -> CGRect {
        let x = row.maxX - trailing - CGFloat(3 - index) * buttonSize
        return CGRect(x: x, y: row.midY - buttonSize / 2, width: buttonSize, height: buttonSize)
    }

    /// How much of button `index` shows at `p`: none while the art still covers it, all once the art has
    /// passed it on its way left.
    static func reveal(_ index: Int, at p: CGFloat, circle: CGRect, row: CGRect) -> CGFloat {
        let artEnd = frame(at: p, circle: circle, row: row).minX + inset + artSize
        let shown = (button(index, row: row).maxX - artEnd) / buttonSize
        return min(max(shown, 0), 1) * DuoDrop.ramp(p, 0, 0.15)
    }
}

/// Previous, Play/Pause and Next over the circle's widened glass, each shown as the art slides past it. C92
/// (D273): pressing one leaves the row open (skip twice, pause and skip); a swipe back toward the circle closes
/// it (`close`), as a scroll of the page does. `c` springs with the glass, so it opens and closes as one.
private struct CircleControls: View, Animatable {
    @Environment(PlayerModel.self) private var player
    var c: CGFloat
    let circle: CGRect
    let row: CGRect
    /// The row is open (or opening): only then can it be touched or found.
    let isShown: Bool
    /// The swipe back.
    let close: () -> Void

    var animatableData: CGFloat {
        get { c }
        set { c = newValue }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if c > 0.01 {
                control(0, "Previous", "backward.fill", 15, "duoCircleControlsPrevious") { player.skipPrevious() }
                control(
                    1,
                    player.isPlaying ? "Pause" : "Play",
                    player.isPlaying ? "pause.fill" : "play.fill",
                    17,
                    "duoCircleControlsPlayPause"
                ) { player.playOrPause() }
                // Never disabled: on the last song it ends the queue (D25), as the mini-player's.
                control(2, "Next", "forward.fill", 15, "duoCircleControlsNext") { player.skipNext() }
            }
        }
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    private func control(
        _ index: Int, _ title: String, _ symbol: String, _ size: CGFloat, _ id: String, action: @escaping () -> Void
    ) -> some View {
        let frame = DuoCircleControlsLayout.button(index, row: row)
        let shown = DuoCircleControlsLayout.reveal(index, at: c, circle: circle, row: row)
        return Button(title, systemImage: symbol, action: action)
        .labelStyle(.iconOnly)
        .font(.system(size: size))
        .foregroundStyle(.primary)
        .frame(width: frame.width, height: frame.height)
        .contentShape(.circle)
        .buttonStyle(CircleControlStyle())
        .opacity(shown)
        .scaleEffect(DuoDrop.lerp(0.6, 1, shown))
        .accessibilityIdentifier(id)
        .simultaneousGesture(DuoCircleControlsLayout.swipeBack(isOn: isShown, close))
        .position(x: frame.midX, y: frame.midY)
    }
}

/// A press shrinks the symbol a little, with the light tap now playing's glass buttons give.
private struct CircleControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.1 : 0.25), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
    }
}
