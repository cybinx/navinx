import SwiftUI
import UIKit

// The page's buttons in the Duo's strip while the mini-player is folded (C86, D267, the owner's: "have the ⋯ menu
// merge into Search when scrolling and moving the circle into position; expands at the top just like the
// miniplayer").
//
// On the cover display, upright, the page's toolbar buttons stack down the strip under Back, and the folded
// circle stands above the rail: a group of four (the album page's Search, ⋯, the heart, Download) runs under
// it. So as the page scrolls and the circle drops into place, the group folds into its first button, Search:
// the other buttons slide up into Search's spot, shrinking and fading, while the group's glass shrinks to the
// one button; at the top of the page, as the circle unfolds, the group spreads out again the other way.
//
// What moves: the group's glass is the system's own. Changing the toolbar's items inside an animation makes
// SwiftUI morph the glass of the strip's capsule (measured on iOS 27.2, C86: the capsule shrinks into the
// first button and grows back out of it, the system fading the other icons out and in). The icons' slide
// into the first button's spot is added here in UIKit (`StripFoldMotion`), on the views the system shows.
// Both start with the fold and the unfold, inside the gate (D149, D151): `DuoChrome` starts them.
//
// While folded the one button is still the page's Search; the other buttons are out of reach until the group
// spreads out again. VoiceOver: the button keeps its label, with an action "Show Buttons" that unfolds the
// mini-player and the group (as the top of the page does).
//
// C87: only a page that uses `StripButtons` has its buttons moved (it says so to `DuoChrome` as it appears):
// Home's and the Library's two buttons (History or Create playlist, and the gear) were taken for a group,
// gathered and faded, and snapped back 0.6 s later. The departing icons slide into Search with no fade of
// their own (the system's glass covers them as it shrinks), and a reversal mid-way plays back from where they
// are. Holding the folded Search (`StripHold`, the owner's ask) spreads the group out again and parks the
// circle under the rail (`DuoChrome.holdSearch`); the page moving folds it again.

/// A page's trailing toolbar group in the Duo's strip: all of it, or only its first button while the strip is
/// folded (`DuoChrome.foldsStrip`). Elsewhere (the phone, the inner display, landscape) always all of it.
struct StripButtons<Kept: View, Rest: View>: ToolbarContent {
    @Environment(DuoChrome.self) private var chrome: DuoChrome?
    /// Only the first button shows.
    let isFolded: Bool
    /// "Show Buttons": brings the rest back (the mini-player's unfold).
    let showButtons: () -> Void
    @ViewBuilder let kept: Kept
    @ViewBuilder let rest: Rest

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            kept
                .accessibilityActions {
                    if isFolded { Button("Show Buttons", action: showButtons) }
                }
                // This page's group is the one the fold moves (C87).
                .onAppear { chrome?.stripGroupAppeared() }
                .onDisappear { chrome?.stripGroupWent() }
            if !isFolded { rest }
        }
    }
}

extension DuoChrome {
    /// Whether a page's strip group shows only its first button: on the cover display upright (the strip with
    /// the rail), while the mini-player is folded or folding there.
    func stripIsFolded(hasRail: Bool, isLandscape: Bool) -> Bool {
        StripFoldRule.folds(chromeFolds: foldsStrip, hasRail: hasRail, isLandscape: isLandscape)
    }
}

/// When the page's strip group is folded (unit-tested).
nonisolated enum StripFoldRule {
    static func folds(chromeFolds: Bool, hasRail: Bool, isLandscape: Bool) -> Bool {
        chromeFolds && hasRail && !isLandscape
    }

    /// The fold's and the unfold's spring: the app's (0.45 s, no bounce).
    static let spring = Animation.spring(duration: 0.45, bounce: 0)
    /// With Reduce Motion, a cross-fade.
    static let fadeTime: TimeInterval = 0.2
    /// The hold on the folded Search that spreads the group out again (C87).
    static let holdTime: TimeInterval = 0.35
}

/// The icons of the strip's group sliding into its first button and back out (UIKit; the glass is SwiftUI's).
@MainActor
enum StripFoldMotion {
    /// How small an icon gets in the first button's spot.
    static let gatheredScale: CGFloat = 0.5
    /// The longest the unfold looks for the group's buttons to show.
    static let lookFor: CFTimeInterval = 0.4

    private static var touched: [UIView] = []
    private static var settle: Task<Void, Never>?

    /// The fold's start, before the toolbar loses the buttons: each slides up into the first button's spot,
    /// shrinking, as the system takes it away (C87: no fade of its own; the system's glass shrinks over it).
    /// From where each is: a spread still under way turns round.
    static func gather() {
        guard !UIAccessibility.isReduceMotionEnabled, let window = UIKitTabBar.controller?.view.window,
              let group = stripGroup(in: window) else { return }
        settle?.cancel()
        StripSpread.current?.stop()
        for item in group.others {
            let view = item.view
            if !touched.contains(where: { $0 === view }) { touched.append(view) }
            UIView.animate(springDuration: 0.45, bounce: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                view.transform = moved(from: item.frame, to: group.first.frame)
            }
        }
        // The views the system took away are put back as they were (if one is used again, it starts clean).
        settle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            finishGone()
        }
    }

    /// The unfold's start, once the toolbar has the buttons again: found as the system shows them, each starts
    /// in the first button's spot, small, and springs out to its place as the system fades it in. Buttons still
    /// shown from a fold turned round mid-way spring back from where they are (C87).
    static func spread() {
        guard !UIAccessibility.isReduceMotionEnabled, UIKitTabBar.controller?.view.window != nil else { return }
        settle?.cancel()
        let shown = touched.filter { $0.window != nil && !$0.isHidden }
        UIView.animate(springDuration: 0.45, bounce: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            for view in shown { view.transform = .identity }
        }
        finishGone()
        StripSpread.start(skipping: shown)
    }

    /// The views the system has taken away, put back as they were.
    private static func finishGone() {
        let gone = touched.filter { $0.window == nil }
        for view in gone {
            view.layer.removeAllAnimations()
            view.transform = .identity
            view.alpha = 1
        }
        touched.removeAll { view in gone.contains { $0 === view } }
    }

    /// The group's one button while folded (C87): the lowest of the strip's single-button capsules (Back, if
    /// there, is above it). Nil if the strip has none.
    static func foldedButton(in window: UIWindow) -> CGRect? {
        let strip = stripRect(in: window)
        guard strip.width > 1 else { return nil }
        return stripCapsules(in: window, strip: strip).values.filter { $0.count == 1 }.map(\.[0].frame)
            .max { $0.minY < $1.minY }
    }

    /// Ends it at once: the views touched as they were.
    static func finish() {
        settle?.cancel()
        settle = nil
        StripSpread.current?.stop()
        for view in touched {
            view.layer.removeAllAnimations()
            view.transform = .identity
            view.alpha = 1
        }
        touched = []
    }

    /// Reduce Motion: a picture of the strip as it is now, fading out while the change happens under it.
    static func crossFade() {
        guard let window = UIKitTabBar.controller?.view.window,
              let picture = window.snapshotView(afterScreenUpdates: false) else { return }
        let strip = stripRect(in: window)
        guard strip.width > 1 else { return }
        // (A picture of the glass taken from the strip alone comes out blank: the window's is clipped to it.)
        let holder = UIView(frame: strip)
        holder.clipsToBounds = true
        holder.isUserInteractionEnabled = false
        picture.frame = window.bounds.offsetBy(dx: -strip.minX, dy: -strip.minY)
        holder.addSubview(picture)
        window.addSubview(holder)
        UIView.animate(withDuration: StripFoldRule.fadeTime, delay: 0, options: [.curveEaseInOut]) {
            holder.alpha = 0
        } completion: { _ in
            holder.removeFromSuperview()
        }
    }

    fileprivate static func moved(from frame: CGRect, to target: CGRect) -> CGAffineTransform {
        CGAffineTransform(translationX: target.midX - frame.midX, y: target.midY - frame.midY)
            .scaledBy(x: gatheredScale, y: gatheredScale)
    }

    fileprivate static func touch(_ view: UIView) { touched.append(view) }

    /// One button of the strip's group: the view holding it in the capsule, and its frame in the window.
    struct Item {
        let view: UIView
        let frame: CGRect
    }

    /// The strip's group: the capsule holding two or more of the toolbar's buttons, from the top down.
    static func stripGroup(in window: UIWindow) -> (first: Item, others: [Item])? {
        let strip = stripRect(in: window)
        guard strip.width > 1 else { return nil }
        let capsules = stripCapsules(in: window, strip: strip)
        guard let items = capsules.values.filter({ $0.count >= 2 }).max(by: { $0.count < $1.count }) else { return nil }
        let sorted = items.sorted { $0.frame.minY < $1.frame.minY }
        return (sorted[0], Array(sorted.dropFirst()))
    }

    /// The toolbar's buttons in the strip, by the capsule holding them.
    private static func stripCapsules(in window: UIWindow, strip: CGRect) -> [ObjectIdentifier: [Item]] {
        var capsules: [ObjectIdentifier: [Item]] = [:]
        func walk(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if String(describing: type(of: view)) == "_UIButtonBarButton" {
                // The capsule (its glass interaction view) and the view in it holding this button.
                var item: UIView = view
                var next = view.superview
                while let current = next, !String(describing: type(of: current)).contains("GlassInteractionView") {
                    item = current
                    next = current.superview
                }
                guard let capsule = next else { return }
                let frame = item.convert(item.bounds, to: window)
                guard strip.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return }
                capsules[ObjectIdentifier(capsule), default: []].append(Item(view: item, frame: frame))
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(window)
        return capsules
    }

    /// The foot of the lowest of the toolbar's buttons standing in the strip, in the window (C104, D280 (9): the
    /// circle keeps clear of them); nil with none there.
    static func lowestButtonFoot(in window: UIWindow) -> CGFloat? {
        let strip = stripRect(in: window)
        guard strip.width > 1 else { return nil }
        return stripCapsules(in: window, strip: strip).values.flatMap { $0 }.map(\.frame.maxY).max()
    }

    /// The strip down the window's trailing edge (the clock, the toolbar's buttons and the side rail).
    static func stripRect(in window: UIWindow) -> CGRect {
        let insets = window.safeAreaInsets
        let width = max(insets.left, insets.right)
        guard width >= 30 else { return .zero }
        let x = insets.right >= insets.left ? window.bounds.width - width : 0
        return CGRect(x: x, y: 0, width: width, height: window.bounds.height)
    }
}

/// The unfold's look for the group's buttons, every frame until they show (or `lookFor` has passed).
@MainActor
private final class StripSpread: NSObject {
    static private(set) var current: StripSpread?
    private var link: CADisplayLink?
    private let started = CACurrentMediaTime()
    /// Buttons already shown (a fold turned round): they spring back on their own.
    private var skipping: [UIView] = []

    static func start(skipping: [UIView] = []) {
        current?.stop()
        let spread = StripSpread()
        spread.skipping = skipping
        current = spread
        let link = CADisplayLink(target: spread, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        spread.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window = UIKitTabBar.controller?.view.window else { return stop() }
        if let group = StripFoldMotion.stripGroup(in: window) {
            stop()
            let others = group.others.filter { item in !skipping.contains { $0 === item.view } }
            for item in others {
                let view = item.view
                view.layer.removeAllAnimations()
                view.transform = StripFoldMotion.moved(from: item.frame, to: group.first.frame)
                StripFoldMotion.touch(view)
            }
            UIView.animate(springDuration: 0.45, bounce: 0, options: [.allowUserInteraction]) {
                for item in others { item.view.transform = .identity }
            }
            return
        }
        if CACurrentMediaTime() - started > StripFoldMotion.lookFor { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        if Self.current === self { Self.current = nil }
    }
}

/// The hold on the folded Search (C87, the owner: "you should be able to HOLD the search button to bring them
/// back"): a long press recognised on the window, taking only touches on the strip's folded button while
/// `DuoChrome.holdsSearch`. A quick tap is the button's own (the filter); once the hold is recognised the
/// button's touch is cancelled, so the filter doesn't open. VoiceOver's "Show Buttons" is untouched.
@MainActor
final class StripHold: NSObject, UIGestureRecognizerDelegate {
    private static let shared = StripHold()
    private weak var chrome: DuoChrome?
    private weak var recognizer: UILongPressGestureRecognizer?

    static func install(for chrome: DuoChrome) {
        shared.chrome = chrome
        guard let window = UIKitTabBar.controller?.view.window,
              shared.recognizer?.view !== window else { return }
        let recognizer = UILongPressGestureRecognizer(target: shared, action: #selector(held))
        recognizer.minimumPressDuration = StripFoldRule.holdTime
        recognizer.delegate = shared
        window.addGestureRecognizer(recognizer)
        shared.recognizer = recognizer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let chrome, chrome.holdsSearch, let window = gestureRecognizer.view as? UIWindow else { return false }
        let point = touch.location(in: window)
        guard StripFoldMotion.stripRect(in: window).contains(point),
              let button = StripFoldMotion.foldedButton(in: window) else { return false }
        return button.insetBy(dx: -4, dy: -4).contains(point)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let chrome, chrome.holdsSearch else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        chrome.holdSearch()
    }
}
