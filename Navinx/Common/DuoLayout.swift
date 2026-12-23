import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// The iPhone Duo (C17). On its cover display (466 x 678 pt) the system keeps an 84 pt strip down one
// side of the window for the clock and the side rail (the tab bar stood on its end, with the toolbar's
// buttons), and the app's pages get the 382 pt that is left as their safe area. The strip is on the
// trailing edge in portrait and on either edge in landscape. Views that run the full width of the
// window, like a chip row, would run into it, so they read how wide the strip is here.
//
// Nothing here looks at the device model: the strip is what tells the Duo's cover display from a phone
// (no iPhone has 60 pt or more of safe area on a side).

/// How much of the window's width the system keeps on each side.
nonisolated struct SideInsets: Equatable, Sendable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0

    /// True on the Duo's cover display, where the system's side rail stands in the strip.
    var hasRail: Bool { leading + trailing >= 60 }

    var width: CGFloat { max(leading, trailing) }
}

extension EnvironmentValues {
    @Entry var sideInsets = SideInsets()
}

extension View {
    /// Reads the window's side insets for everything below (set once, on the root of the tabs), and keeps
    /// them in `insets` for the view that owns it.
    func readsSideInsets(_ insets: Binding<SideInsets>) -> some View {
        modifier(ReadsSideInsets(insets: insets))
    }

    /// Keeps a row that scrolls past its frame (a chip row, Settings' tab strip) out of the
    /// Duo's side strip: what it draws ends where the pages do. A scroll view draws into the safe area
    /// (and with `scrollClipDisabled` past it), so it's masked to its layout frame, with room above and
    /// below for the glass's shadow. Nothing changes on a phone.
    func clippedToPages() -> some View {
        modifier(ClippedToPages())
    }
}

private struct ReadsSideInsets: ViewModifier {
    @Binding var insets: SideInsets
    #if DEBUG
    nonisolated static let noRail = ProcessInfo.processInfo.arguments.contains("-UITestNoRail")
    #endif

    func body(content: Content) -> some View {
        content
            .environment(\.sideInsets, insets)
            .onGeometryChange(for: SideInsets.self) { proxy in
                #if DEBUG
                // `-UITestNoRail` (C92): a turned phone standing in for the Duo's inner display, whose window has no
                // rail's insets (a turned phone has them on both sides).
                if Self.noRail { return SideInsets() }
                #endif
                return SideInsets(leading: proxy.safeAreaInsets.leading, trailing: proxy.safeAreaInsets.trailing)
            } action: { insets = $0 }
    }
}

private struct ClippedToPages: ViewModifier {
    @Environment(\.sideInsets) private var sideInsets

    @ViewBuilder
    func body(content: Content) -> some View {
        if sideInsets.hasRail {
            content.mask { Rectangle().padding(.vertical, -60) }
        } else {
            content
        }
    }
}

/// `scrollsToPageEdges(margin:)` on the iPhone (N102, D387). On the Duo's cover display SwiftUI runs a sideways scroll
/// view on under the side strip; in the simulator it also gives the scroll view the strip as room at its end, but on
/// the owner's Duo it didn't, so a row stopped 84 pt short: its last cards stayed under the strip and the hero's last
/// card half in it. Here the scroll view takes the strip as its own (`ignoresSafeArea`, so the system adds nothing)
/// and the strip's width is added to that end's margin, so the row ends at the page's edge either way. Without the
/// rail only `margin` is set.
struct ScrollsToPageEdges: ViewModifier {
    let margin: CGFloat
    @Environment(\.sideInsets) private var sideInsets

    func body(content: Content) -> some View {
        let rail = sideInsets.hasRail
        content
            .contentMargins(.leading, margin + (rail ? sideInsets.leading : 0), for: .scrollContent)
            .contentMargins(.trailing, margin + (rail ? sideInsets.trailing : 0), for: .scrollContent)
            .ignoresSafeArea(.container, edges: rail ? .horizontal : [])
    }
}

/// The Duo's inner display with now playing open (C30 bug 17, D122): the app with its tabs keeps the half
/// left of the hinge, as it is with the player closed but without the mini-player, and now playing takes
/// the half right of it. Open or half open alike; the cover display (closed) keeps the full-screen player.
/// The inner display runs the app in landscape, 951 x 669 pt, two halves of about the cover display's size
/// side by side, with the hinge down the middle. UIKit says how far the hinge is open but not where it is,
/// so its place is the window's middle.
nonisolated enum DuoSplit {
    /// The narrowest window that splits: the inner display is 951 pt wide, the cover display at most 678.
    static let minimumWidth: CGFloat = 800

    static func applies(hinge: HingePosture, window: CGSize) -> Bool {
        guard hinge == .fullyOpen || hinge == .partiallyOpen else { return false }
        return window.width >= narrowest && window.width > window.height
    }

    #if DEBUG
    /// `-UITestSplitOnCover` (C97): the cover display turned (678 pt wide) splits too, so the Duo's own side
    /// rail, its strip and its tab bar's change of kind can be filmed when DeviceHub's Open can't be pressed.
    private static let narrowest: CGFloat = ProcessInfo.processInfo.arguments.contains("-UITestSplitOnCover") ? 600 : minimumWidth
    #else
    private static let narrowest = minimumWidth
    #endif

    /// The hinge's place across the window.
    static func hinge(in window: CGSize) -> CGFloat { (window.width / 2).rounded() }

    /// Now playing's half, in the window, the strip's part of it included.
    static func playerArea(in window: CGSize) -> CGRect {
        let hinge = hinge(in: window)
        return CGRect(x: hinge, y: 0, width: window.width - hinge, height: window.height)
    }
}

extension EnvironmentValues {
    /// Where now playing opens to, in the window, when it isn't the whole window (the Duo's inner display,
    /// `DuoSplit`); nil in the full-screen presentation.
    @Entry var nowPlayingArea: CGRect?
}

#if DEBUG
/// `-UITestOrientation left|right|portrait` (debug builds, for the UI tests and screenshots): turns the
/// scene by asking for the geometry. On the iPhone Duo `XCUIDevice.orientation` does nothing, but this
/// rotates the scene with the real insets (`landscapeLeft` puts the strip on the right).
struct UITestOrientation: UIViewControllerRepresentable {
    static var requested: UIInterfaceOrientationMask? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-UITestOrientation"), index + 1 < arguments.count else { return nil }
        switch arguments[index + 1] {
        case "left": return .landscapeLeft
        case "right": return .landscapeRight
        case "portrait": return .portrait
        default: return nil
        }
    }

    /// `-UITestInnerTraits [compact|regular]`: nil without it; else the horizontal size class to force, if one is named.
    static var innerTraits: UIUserInterfaceSizeClass?? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-UITestInnerTraits") else { return nil }
        guard index + 1 < arguments.count else { return .some(nil) }
        switch arguments[index + 1] {
        case "compact": return .some(.compact)
        case "regular": return .some(.regular)
        default: return .some(nil)
        }
    }

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if let scene = view.window?.windowScene, let horizontal = UITestOrientation.innerTraits {
                // `-UITestInnerTraits [compact|regular]` (C99): the turned cover display given the inner display's
                // traits (951 x 669 pt is not vertically compact), so its navigation bars lay their titles out as there.
                scene.traitOverrides.verticalSizeClass = .regular
                if let horizontal { scene.traitOverrides.horizontalSizeClass = horizontal }
                for window in scene.windows {
                    window.traitOverrides.verticalSizeClass = .regular
                    if let horizontal { window.traitOverrides.horizontalSizeClass = horizontal }
                }
            }
            // `-UITestTopInset <points>` (C100): the turned cover display has no status bar; the inner display has one
            // over both halves. The root's safe area gets a top band of that height, which what covers the status bar
            // reaches into as there.
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-UITestTopInset"), index + 1 < arguments.count,
               let top = Double(arguments[index + 1]), let root = view.window?.rootViewController {
                root.additionalSafeAreaInsets.top = top
            }
            // `-UITestSpyTouches` (C104 part 2): every touch's hit view and the gesture recognizers on its way up,
            // with their states as it ends.
            if arguments.contains("-UITestSpyTouches"), let window = view.window, !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchSpy }) {
                window.addGestureRecognizer(TouchSpy())
            }
            guard let mask = UITestOrientation.requested, let scene = view.window?.windowScene else { return }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
            // C104: asked again each time the scene comes back to the front (it came back upright, so a test that
            // leaves the app and returns lost the turned stand-in).
            guard returns == nil else { return }
            returns = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) { [weak scene] _ in
                MainActor.assumeIsolated { scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in } }
            }
        }

        private var returns: (any NSObjectProtocol)?
    }
}

/// `-UITestSpyTouches` (debug, C104 part 2: taps that did nothing): a recognizer on the window that never recognises
/// and takes nothing from anyone. For each touch it logs the view hit and, as the touch ends, every gesture
/// recognizer on the views from there up to the window with the state it ended in (`TouchSpy` lines).
final class TouchSpy: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var watched: [(UIGestureRecognizer, String)] = []

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, let window = view as? UIWindow else { return }
        let point = touch.location(in: window)
        var chain: [String] = []
        watched = []
        var current: UIView? = window.hitTest(point, with: event)
        while let view = current {
            if chain.count < 9 { chain.append(String("\(type(of: view))".prefix(30))) }
            for recognizer in view.gestureRecognizers ?? [] where !(recognizer is TouchSpy) {
                watched.append((recognizer, "\(type(of: recognizer))@\(String("\(type(of: view))".prefix(16)))\(recognizer.isEnabled ? "" : "(off)")\(recognizer.cancelsTouchesInView ? "" : "(passes)")"))
            }
            current = view.superview
        }
        NSLog("TouchSpy down %.0f,%.0f hit=%@", point.x, point.y, chain.joined(separator: "<"))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { report("up", touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { report("cancelled", touches) }

    private func report(_ how: String, _ touches: Set<UITouch>) {
        let point = touches.first.map { $0.location(in: view) } ?? .zero
        let watched = watched
        // (A turn of the run loop on: the others have settled by then.)
        DispatchQueue.main.async {
            let names = ["possible", "began", "changed", "ended", "cancelled", "failed"]
            // (Only those that did something: the rest stayed possible.)
            let states = watched.filter { $0.0.state != .possible }.map { "\($0.1)=\(names[min($0.0.state.rawValue, 5)])" }
            NSLog("TouchSpy %@ %.0f,%.0f %@", how, point.x, point.y, states.joined(separator: " "))
        }
        state = .failed
    }
}
#endif
