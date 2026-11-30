import UIKit

/// The Home bar's title ("Navinx") on split view's way, open and close (C99).
///
/// UIKit lays the title out in two fonts and at two margins: the half's (bigger text, 16 pt in) while the bar is a bar
/// beside the player, the whole width's (20 pt in) once the bar is the rail again. Logged on the stand-in, frame by
/// frame: the margin changes in one step half way through (4 pt), and on the close's last frames UIKit lays the title
/// out three times in a row (at 20, then 10.7, then 29.3 pt across, the half's size, then the whole width's) before it
/// stands at its place. C90–C98 moved the title control itself by its `transform`, scaled by the controls' heights:
///   - the text's width doesn't keep that ratio (the two fonts' words differ in shape), so the drawn text arrived 8 pt
///     narrow (82 of 90 pt) and grew to the right at the hand-over;
///   - the ride's transform was taken off at the hand-over, so UIKit's three layouts after it showed as they came;
///   - and UIKit sets the control's frame as it lays the bar out: a frame set on a transformed view comes out scaled
///     (logged, with the ride's scale on: the label laid out 90 x 41 instead of 90 x 34, never reaching its place).
/// Now the label's drawing is moved, through the control layer's `sublayerTransform` (UIKit's frames untouched): its
/// leading edge, its middle and its width go from the whole width's frame to the half's (as the last rest beside the
/// player found it, so UIKit's margin step on the way doesn't show), frame by frame and as UIKit lays it out. At the
/// close's end the title stays drawn at the whole width's frame until UIKit has laid it out there (`end(holdAt:)`).
@MainActor
final class SplitTitleRide: NSObject {
    static let shared = SplitTitleRide()

    /// The title control drawn moved (its layer's `sublayerTransform` is ours until the ride or the hold ends).
    private weak var control: UIView?
    /// The ride's frame now: the whole width's frame and the split's value (redrawn as UIKit lays the label out).
    private var ride: (strip: CGRect, master: CGFloat)?
    /// The label's frame at rest beside the player, in this window size (the ride's other end).
    private var beside: (window: CGSize, frame: CGRect)?
    /// C103: on the first open in a window size the label's rest frame beside the player isn't known yet, and UIKit's
    /// own layout is the ride's end as it comes: its margin steps once on the way (logged: 20 to 17 pt in one frame,
    /// C99's follow-up), so that layout is followed eased over a few frames. Nil once `beside` is known.
    private var eased: (frame: CGRect, at: CFTimeInterval)?
    /// After the close: the frame the title is held at until UIKit lays it out there.
    private var settling: (frame: CGRect, since: CFTimeInterval, matched: Int)?
    private var link: CADisplayLink?
    private var commitWatch: CFRunLoopObserver?
    private var watches: [NSKeyValueObservation] = []
    private var isDrawing = false

    /// How long the close's end waits for UIKit's layout to reach the whole width's frame.
    static let settleLimit: CFTimeInterval = 1.0

    /// The title's text, inside its control.
    static func label(in control: UIView) -> UILabel? {
        if let label = control as? UILabel { return label }
        for view in control.subviews {
            if let found = label(in: view) { return found }
        }
        return nil
    }

    /// The label's frame in the window as UIKit lays it out (the ride's move left out).
    static func laidOutLabel(of control: UIView, in window: UIWindow) -> CGRect? {
        guard let label = label(in: control), label.bounds.width > 1 else { return nil }
        let kept = control.layer.sublayerTransform
        control.layer.sublayerTransform = CATransform3DIdentity
        defer { control.layer.sublayerTransform = kept }
        return label.convert(label.bounds, to: window)
    }

    /// One frame of the ride: the label drawn `master` of the way from `strip` (its frame at the whole width, in the
    /// window) to its frame beside the player.
    func follow(control: UIView, window: UIWindow, strip: CGRect, master: CGFloat) {
        settling = nil
        if let old = self.control, old !== control {
            Self.put(old, CATransform3DIdentity)
            stopWatching()
        }
        if self.control !== control || link == nil { watch(control) }
        self.control = control
        ride = (strip, master)
        draw()
    }

    /// The ride is over. `holdAt`: the close's end, the frame the title is held at until UIKit lays it out there;
    /// nil puts it back at once.
    func end(holdAt frame: CGRect?) {
        ride = nil
        guard let control else { return stopWatching() }
        guard let frame, control.window != nil, !UIAccessibility.isReduceMotionEnabled else { return finish() }
        settling = (frame, CACurrentMediaTime(), 0)
        if link == nil { watch(control) }
        draw()
    }

    /// Drawn on every frame, after the frame's layout just before Core Animation commits (as the train is, C98), and
    /// as UIKit lays the label out (SwiftUI lays the bar out during the commit itself).
    private func watch(_ control: UIView) {
        stopWatching()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_999_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.draw(layout: true) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        commitWatch = observer
        if let label = Self.label(in: control) {
            for layer in [control.layer, label.layer] {
                watches.append(layer.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                    ifOnMainThread { self?.draw() }
                })
                watches.append(layer.observe(\.position, options: [.new]) { [weak self] _, _ in
                    ifOnMainThread { self?.draw() }
                })
            }
        }
    }

    @objc private func tick() { draw(counts: true) }

    private func draw(layout: Bool = false, counts: Bool = false) {
        guard !isDrawing else { return }
        guard let control, let window = control.window, ride != nil || settling != nil else { return finish() }
        isDrawing = true
        defer { isDrawing = false }
        if layout { window.layoutIfNeeded() }
        guard let holder = control.superview, let laidOut = Self.laidOutLabel(of: control, in: window) else { return finish() }
        let to: CGRect
        if let settling {
            let arrived = SplitCloseGeometry.titleArrived(laidOut: laidOut, strip: settling.frame)
            if counts { self.settling?.matched = arrived ? settling.matched + 1 : 0 }
            if (self.settling?.matched ?? 0) >= 2 { return finish() }
            if CACurrentMediaTime() - settling.since > Self.settleLimit { return slideHome() }
            to = settling.frame
        } else if let ride {
            if ride.master >= 1 {
                beside = (window.bounds.size, laidOut)
                eased = nil
            }
            let end = beside.flatMap { $0.window == window.bounds.size ? $0.frame : nil } ?? easedLayout(laidOut)
            to = SplitCloseGeometry.titleFrame(beside: ride.master >= 1 ? laidOut : end, strip: ride.strip, master: ride.master)
        } else {
            return finish()
        }
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            SplitTrain.settle(control.layer)
            let centre = holder.convert(control.center, to: window)
            control.layer.sublayerTransform = CATransform3DMakeAffineTransform(
                SplitCloseGeometry.titleTransform(label: laidOut, controlCentre: centre, to: to))
            CATransaction.commit()
        }
    }

    /// UIKit's layout of the label, followed with a time constant of 60 ms (a step of its margin is spread over a
    /// few frames, and it's there well before the ride's end).
    private func easedLayout(_ laidOut: CGRect) -> CGRect {
        let now = CACurrentMediaTime()
        guard let last = eased else {
            eased = (laidOut, now)
            return laidOut
        }
        let share = CGFloat(1 - exp(-min(max(now - last.at, 0), 0.1) / 0.06))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { abs(b - a) < 0.1 ? b : a + (b - a) * share }
        let frame = CGRect(x: mix(last.frame.minX, laidOut.minX), y: mix(last.frame.minY, laidOut.minY),
                           width: mix(last.frame.width, laidOut.width), height: mix(last.frame.height, laidOut.height))
        eased = (frame, now)
        return frame
    }

    /// UIKit settled somewhere other than the whole width's frame: the title slides there rather than jump.
    private func slideHome() {
        guard let control else { return finish() }
        let slide = CABasicAnimation(keyPath: "sublayerTransform")
        slide.fromValue = NSValue(caTransform3D: control.layer.sublayerTransform)
        slide.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        slide.duration = 0.2
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        finish()
        control.layer.add(slide, forKey: "titleHome")
    }

    private func finish() {
        settling = nil
        ride = nil
        eased = nil
        stopWatching()
        if let control { Self.put(control, CATransform3DIdentity) }
        control = nil
    }

    private func stopWatching() {
        link?.invalidate()
        link = nil
        if let commitWatch { CFRunLoopObserverInvalidate(commitWatch) }
        commitWatch = nil
        watches.forEach { $0.invalidate() }
        watches = []
    }

    private static func put(_ control: UIView, _ transform: CATransform3D) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        control.layer.sublayerTransform = transform
        CATransaction.commit()
    }
}
