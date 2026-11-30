import UIKit

// C98 (the owner on a real Duo, 1.1.1 (2): "the animations are perfect for the icons but the backdrop for the glass
// background is a little buggy still for the tabs, same with the settings background and history"). The icons
// ride the split's value frame by frame (C97); their glass didn't, because on iOS 27.2 it isn't drawn by the views
// that were moved:
// - The tab bar's glass is a `_GlassGroupView` beside the bar (under `_UIBottomTabBarGroupView`; the rail's under
//   its platter), whose element matches the platter's layer by the render server's match animations (bounds,
//   position, corner radius). The train moves the bar's drawing (`sublayerTransform`), which the match doesn't
//   follow: the glass stood where UIKit lays the bar out, and kept the bar's wide shape into the rail.
// - The toolbar's glass is SwiftUI's signed-distance glass (`CASDFElementLayer`s under an `SDFLayer`), one capsule
//   round both buttons. C97 moved the capsule's holder as one piece and each button on to its own place, so the
//   buttons left the capsule: beside the player it's wide (History and the gear side by side), in the strip tall.
// So while the split moves, the system's glass is hidden and a glass of the system's own kind (`UIGlassEffect`) is
// drawn where the icons are, its frame worked out from the same value each frame: its place and its shape go from
// one rest's capsule to the other's. At each end it stands exactly on the system's glass, which takes over.

/// Runs `body` if this is the main thread. C103: a watched layer's change can come from another thread (SwiftUI's
/// renderer moves its glass's layers from one of its own: a crash as split view opened, `MainActor.assumeIsolated`
/// trapping in the toolbar glass's watch under `DisplayList.ViewUpdater.renderAsync`). Off the main thread the change
/// is passed over: what is watched is drawn again from the main thread before the frame's commit.
nonisolated func ifOnMainThread(_ body: @MainActor () -> Void) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated(body)
}

/// One glass drawn in the system's place while the split moves.
@MainActor
final class GlassStandIn {
    private(set) var view: UIVisualEffectView?

    /// Draws it at `rect` (in `space`), as a child of `holder` at `index` (under what it stands behind).
    func draw(_ rect: CGRect, in space: UIView, holder: UIView, below sibling: UIView?) {
        let glass: UIVisualEffectView
        if let view, view.superview === holder {
            glass = view
        } else {
            view?.removeFromSuperview()
            glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
            glass.cornerConfiguration = .capsule()
            glass.isUserInteractionEnabled = false
            if let sibling, sibling.superview === holder {
                holder.insertSubview(glass, belowSubview: sibling)
            } else {
                holder.insertSubview(glass, at: 0)
            }
            view = glass
        }
        UIView.performWithoutAnimation {
            glass.layer.removeAllAnimations()
            glass.frame = holder.convert(rect, from: space)
            glass.layoutIfNeeded()
        }
    }

    func remove() {
        view?.removeFromSuperview()
        view = nil
    }
}

/// The tab bar's glass while the train runs (`SplitTrain`).
@MainActor
final class TabGlassStandIn {
    private let glass = GlassStandIn()
    /// The system's glass made transparent here, put back by `remove`.
    private var cleared: [UIView] = []

    /// Draws the glass at `rect` (in `space`, the tab bar controller's view) and hides the system's.
    func draw(_ rect: CGRect, in space: UIView, bar: UITabBar) {
        // Under the bar and the rail (both in the tab container), over the pages.
        var container: UIView? = bar.superview
        while let current = container, String(describing: type(of: current)) != "_UITabContainerView" { container = current.superview }
        guard let holder = container ?? bar.superview?.superview else { return }
        for group in Self.systemGlass(in: holder) where group.alpha > 0 {
            group.alpha = 0
            if !cleared.contains(where: { $0 === group }) { cleared.append(group) }
        }
        glass.draw(rect, in: space, holder: holder, below: holder.subviews.first)
    }

    func remove() {
        glass.remove()
        for view in cleared { view.alpha = 1 }
        cleared = []
    }

    /// The tab bar's and the rail's glass (not the mini-player's, nor Search's own circle): each `_GlassGroupView`
    /// whose element follows a tab bar's platter.
    static func systemGlass(in holder: UIView) -> [UIView] {
        var found: [UIView] = []
        func visit(_ layer: CALayer) {
            if let view = layer.delegate as? UIView, String(describing: type(of: view)) == "_GlassGroupView" {
                if let source = matchSource(in: layer)?.delegate as? UIView,
                   String(describing: type(of: source)) == "_UITabBarItemPlatterView",
                   !(source.superview.map { String(describing: type(of: $0)) == "_UITabBarAuxiliaryView" } ?? false) {
                    found.append(view)
                }
                return
            }
            layer.sublayers?.forEach(visit)
        }
        visit(holder.layer)
        return found
    }

    /// The layer a glass group's element is matched to (its "match-position" animation's source).
    private static func matchSource(in layer: CALayer) -> CALayer? {
        if String(describing: type(of: layer)) == "CASDFElementLayer",
           let move = layer.animation(forKey: "match-position") {
            return move.value(forKey: "sourceLayer") as? CALayer
        }
        for sub in layer.sublayers ?? [] {
            if let source = matchSource(in: sub) { return source }
        }
        return nil
    }
}

/// The toolbar's glass while its buttons ride between the strip and the half's navigation bar
/// (`DuoSplitChrome.followToolbar`). SwiftUI draws the buttons through their glass (its portal), so they show only
/// inside it: a stand-in glass can't replace it. Its own layers (the backdrop, the signed-distance shape and its
/// element, the portal) are set to the frame on the way instead, each frame, and put back at the end.
@MainActor
final class ToolbarGlassShape {
    static let shared = ToolbarGlassShape()
    /// The layers reshaped (outermost first), and where the glass was laid out when last seen (in the window).
    private var shaped: [CALayer] = []
    private var watches: [NSKeyValueObservation] = []
    private weak var window: UIWindow?
    private var laidOut: CGRect = .null
    /// Where the glass is drawn this frame (in the window).
    private var target: CGRect = .null
    private var isApplying = false

    /// Sets the glass drawn by `holder` (a signed-distance glass holder with one capsule, laid out at `laidOut` in the
    /// window) to `rect`.
    func reshape(holder: UIView, laidOut: CGRect, to rect: CGRect, window: UIWindow) {
        self.window = window
        self.laidOut = laidOut
        target = rect
        // Found as laid out (or as reshaped before), then set outermost first: a layer's frame is set in its
        // holder's, which may itself have just been set.
        var found: [CALayer] = []
        func visit(_ layer: CALayer) {
            if let parent = layer.superlayer, layer.bounds.width > 1 {
                let frame = parent.convert(layer.frame, to: window.layer)
                let matches = abs(frame.minX - laidOut.minX) < 1 && abs(frame.minY - laidOut.minY) < 1
                    && abs(frame.width - laidOut.width) < 1 && abs(frame.height - laidOut.height) < 1
                if matches || shaped.contains(where: { $0 === layer }) { found.append(layer) }
            }
            layer.sublayers?.forEach(visit)
        }
        for top in holder.layer.sublayers ?? [] where !(top.delegate is UIView) { visit(top) }
        if found.count != shaped.count || zip(found, shaped).contains(where: { $0 !== $1 }) {
            shaped = found
            // SwiftUI lays these layers out again during the commit, after anything drawn before it (logged: put
            // back to the laid-out frame, the element left half-moved): each change of theirs is answered at once.
            watches = found.flatMap { layer in
                [layer.observe(\.position, options: [.new]) { [weak self] _, _ in ifOnMainThread { self?.apply() } },
                 layer.observe(\.bounds, options: [.new]) { [weak self] _, _ in ifOnMainThread { self?.apply() } }]
            }
        }
        apply()
    }

    private func apply() {
        guard !isApplying, let window, !target.isNull else { return }
        isApplying = true
        for layer in shaped {
            // The portal draws the buttons over the glass, from where they are: it's only widened to take them in.
            let isPortal = String(describing: type(of: layer)).contains("Portal")
            set(layer, to: isPortal && !laidOut.isNull ? target.union(laidOut) : target, in: window)
        }
        isApplying = false
    }

    private func set(_ layer: CALayer, to rect: CGRect, in window: UIWindow) {
        guard let parent = layer.superlayer else { return }
        let frame = parent.convert(rect, from: window.layer)
        guard layer.frame != frame else { return }
        layer.removeAllAnimations()
        layer.frame = frame
        if String(describing: type(of: layer)).contains("Element") { layer.cornerRadius = min(rect.width, rect.height) / 2 }
    }

    /// The glass back at its own layout (the train's end).
    func restore() {
        watches = []
        target = laidOut
        apply()
        shaped = []
        laidOut = .null
        target = .null
    }
}
