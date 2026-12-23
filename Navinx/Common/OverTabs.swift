import AppCore
import PlaybackKit
import SwiftUI

// Settings over the tabs (C78, D259, the owner's choice of 2026-11-21).
//
// Settings, Add Server and every page pushed from them (Storage's Playlist Downloads, Import Music and its
// pages, Missing Music) are laid over the whole tab view as one stack of pages, not pushed onto a tab's: they
// cover the tab bar and the mini-player like a page laid over the app, and a swipe back uncovers both where
// they were. Nothing is hidden and shown any more (C30's hiding and C65's return on a swipe are gone).

/// A page on the stack over the tabs.
struct OverTabsPage: Hashable {
    let route: LibraryRoute
}

extension LibraryRoute {
    /// One of the tabs' own pages (an album, a playlist, Liked Songs…): asked from a page over the tabs, it
    /// closes them and opens in the tab underneath. Everything else (Settings and the pages that belong to
    /// it) opens over the tabs.
    var opensInTab: Bool {
        switch self {
        case .album, .artist, .playlist, .favorites, .downloads, .history, .latestReleases: true
        default: false
        }
    }
}

extension [OverTabsPage] {
    /// Opens `route` over the tabs, unless it is already on top (a second tap while it slides in). A page of
    /// the tabs' own clears the stack instead and is handed back, to open in the tab underneath.
    mutating func open(_ route: LibraryRoute) -> LibraryRoute? {
        if route.opensInTab {
            removeAll()
            return route
        }
        if last?.route != route { append(OverTabsPage(route: route)) }
        return nil
    }
}

extension EnvironmentValues {
    /// Opens a page over the tabs (Settings' gear), or in the current tab if it is one of theirs.
    @Entry var openOverTabs: (LibraryRoute) -> Void = { _ in }
    /// Closes the pages over the tabs (C104: Settings draws its own Back button on the Duo, in its column).
    @Entry var closeOverTabs: (() -> Void)?
}

// How (C78's trial, `docs/log/C78.md`). A SwiftUI `NavigationStack` around the `TabView` doesn't hold: SwiftUI
// folds the tabs' own stacks into it (their bars went, and a page pushed in a tab went over the tab bar). A
// `UINavigationController` around a hosting controller of the tabs pushed well, but the tabs left the window
// under the push, so every `.task` in them was cancelled and ran again on the way back (Home dealt its mixes
// anew), and its own swipe back doesn't start under a hidden bar. So the pages are *presented* over the tabs,
// UIKit's way, in the tabs' own context (`overCurrentContext`, so on the Duo's split they cover the app's half
// only): the tabs stay in the window, untouched, under them. The slide in and out is drawn as a push's
// (`OverTabsSlide`) and a swipe of their own takes them off with the finger (`SwipeOut`). Inside, the pages have
// a SwiftUI stack of their own (their bars, back buttons and `dismiss`). A hosting controller starts with an
// environment of its own, so `MainTabView` hands both what the pages found in a tab's stack (`HandedEnvironment`).

/// The tabs, with the pages over them presented by UIKit (C78).
struct OverTabsStack<Root: View, Pages: View>: UIViewControllerRepresentable {
    @Binding var path: [OverTabsPage]
    let root: Root
    /// The pages over the tabs: the first one and a binding to the ones above it.
    let pages: (LibraryRoute, Binding<[OverTabsPage]>) -> Pages

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        // The tabs' hosting controller inside a plain one: UIKit lays the pages into the tabs' superview, and
        // that has to be inside this controller's view for SwiftUI to find them for VoiceOver (laid next to it,
        // in SwiftUI's own host, XCUITest found nothing of them).
        let holder = OverTabsHolder()
        let tabs = UIHostingController(rootView: AnyView(root))
        holder.tabs = tabs
        // The pages are laid over the tabs' view only (the Duo's split narrows it).
        tabs.definesPresentationContext = true
        holder.addChild(tabs)
        tabs.view.frame = holder.view.bounds
        tabs.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.view.addSubview(tabs.view)
        tabs.didMove(toParent: holder)
        context.coordinator.tabs = tabs
        #if DEBUG
        if UITestHooks.paintsHosts {
            holder.view.backgroundColor = .cyan
            tabs.view.backgroundColor = .magenta
        }
        #endif
        return holder
    }

    func updateUIViewController(_ holder: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.path = $path
        coordinator.tabs?.rootView = AnyView(root)
        // C104 (D280 (2)): on the Duo the tabs' host has no background of its own (a hosting controller's is the
        // system's, black in dark mode and white in light): where a frame of split view's motion leaves its pages
        // short of its edge, the page's background behind it shows (`MainTabView`), not another colour.
        #if DEBUG
        let paints = UITestHooks.paintsHosts
        #else
        let paints = false
        #endif
        if UIKitTabBar.isDuo, !paints, let host = coordinator.tabs?.viewIfLoaded, host.backgroundColor != .clear {
            host.backgroundColor = .clear
        }
        guard let first = path.first else {
            // Closed by the back button, a page of the tabs' own or a link: slid off. (The pages keep what they
            // show until they have gone.)
            coordinator.close()
            return
        }
        let above = Binding(
            get: { Array(path.dropFirst()) },
            set: { pages in path = path.isEmpty ? [] : [path[0]] + pages }
        )
        coordinator.show(AnyView(pages(first.route, above)))
    }

    /// The tabs go (signed out, another account): the pages over them go at once with them, or they'd stay in
    /// the window over whatever comes next.
    static func dismantleUIViewController(_ holder: UIViewController, coordinator: Coordinator) {
        coordinator.tabs?.presentedViewController?.dismiss(animated: false)
    }

    @MainActor
    final class Coordinator: NSObject, UIViewControllerTransitioningDelegate {
        weak var tabs: UIHostingController<AnyView>?
        var path: Binding<[OverTabsPage]>?
        private var pages: UIHostingController<AnyView>?
        private let swipe = SwipeOut()
        private var isClosing = false

        override init() {
            super.init()
            swipe.canStart = { [weak self] in
                guard let self, let pages, !isClosing, pages.transitionCoordinator == nil else { return false }
                return (path?.wrappedValue.count ?? 0) <= 1
            }
            swipe.started = { [weak self] in self?.close() }
        }

        func show(_ content: AnyView) {
            if let pages, !isClosing {
                pages.rootView = content
                return
            }
            guard let tabs, tabs.presentedViewController == nil else { return }
            // A new host each time, so the pages start afresh as a push did (Settings on its first page).
            let pages = UIHostingController(rootView: content)
            pages.modalPresentationStyle = .overCurrentContext
            pages.transitioningDelegate = self
            // VoiceOver stays on the pages, not on the tabs under them.
            pages.view.accessibilityViewIsModal = true
            swipe.attach(to: pages.view)
            self.pages = pages
            tabs.present(pages, animated: true)
        }

        func close() {
            guard let pages, !isClosing, pages.presentingViewController != nil else { return }
            isClosing = true
            pages.dismiss(animated: true)
        }

        /// The slide off has ended: gone, or (a swipe let go halfway) back where it was.
        private func closed(_ isGone: Bool) {
            isClosing = false
            guard isGone else { return }
            pages = nil
            if let path, !path.wrappedValue.isEmpty { path.wrappedValue = [] }
        }

        func animationController(
            forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController
        ) -> (any UIViewControllerAnimatedTransitioning)? {
            OverTabsSlide(isOpening: true, tabs: tabs?.view) { _ in }
        }

        func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
            OverTabsSlide(isOpening: false, tabs: tabs?.view) { [weak self] isGone in self?.closed(isGone) }
        }

        func interactionControllerForDismissal(
            using animator: any UIViewControllerAnimatedTransitioning
        ) -> (any UIViewControllerInteractiveTransitioning)? {
            swipe.interaction
        }
    }
}

/// The plain controller that holds the tabs (C78). C103: on the Duo the pages laid over the tabs keep to the tabs'
/// frame as it changes under them. Split view narrows and widens the app frame by frame, and UIKit resizes a
/// presentation only for a rotation: filmed, Settings stayed as wide as it was when presented, its page and its
/// column running under the player that opened beside it.
final class OverTabsHolder: UIViewController {
    weak var tabs: UIViewController?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // (Not during the pages' own slide in or out, which moves them by a transform. A phone's as in 1.1, D275.)
        guard UIKitTabBar.isDuo, let pages = tabs?.presentedViewController, pages.transitionCoordinator == nil,
              !pages.isBeingPresented, !pages.isBeingDismissed,
              let container = pages.presentationController?.containerView, let space = container.superview else { return }
        let frame = space.convert(view.bounds, from: view)
        if container.frame != frame { container.frame = frame }
        if let page = pages.viewIfLoaded, page.superview === container, page.transform.isIdentity, page.frame != container.bounds {
            page.frame = container.bounds
            page.setNeedsLayout()
        }
    }
}

/// The swipe that takes the pages over the tabs off (C78): from the left edge, or a swipe right from anywhere
/// that isn't on a row scrolled away from its start or on a slider, as iOS 26's own swipe back goes. Only while
/// the pages' own stack is at its first page; above it, that stack's swipe goes back a page.
@MainActor
final class SwipeOut: NSObject, UIGestureRecognizerDelegate {
    /// Whether a swipe may start now.
    var canStart: () -> Bool = { false }
    /// A swipe has started: the slide off begins, driven by `interaction`.
    var started: () -> Void = {}
    private(set) var interaction: UIPercentDrivenInteractiveTransition?
    /// How close to the edge a swipe starts to count as the edge's (the sideways rows don't take it then).
    private static let edge: CGFloat = 24

    func attach(to view: UIView) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    @objc private func moved(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view else { return }
        let width = max(view.bounds.width, 1)
        let progress = min(max(pan.translation(in: view).x / width, 0), 1)
        switch pan.state {
        case .began:
            let interaction = UIPercentDrivenInteractiveTransition()
            interaction.completionCurve = .easeOut
            self.interaction = interaction
            started()
        case .changed:
            interaction?.update(progress)
        case .ended:
            let speed = pan.velocity(in: view).x
            if speed > 500 || (progress > 0.5 && speed > -200) { interaction?.finish() } else { interaction?.cancel() }
            interaction = nil
        default:
            interaction?.cancel()
            interaction = nil
        }
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer, let view = pan.view, canStart() else { return false }
        let velocity = pan.velocity(in: view)
        guard velocity.x > 0, abs(velocity.x) > abs(velocity.y) else { return false }
        let start = pan.location(in: view).x - pan.translation(in: view).x
        if start <= Self.edge { return true }
        // A sideways row (Settings' pages, the tab strip) scrolled away from its start scrolls back first.
        var current = view.hitTest(pan.location(in: view), with: nil)
        while let candidate = current, candidate !== view {
            if let scroll = candidate as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1,
               scroll.contentOffset.x > -scroll.adjustedContentInset.left + 1 {
                return false
            }
            current = candidate.superview
        }
        return true
    }

    /// Not on a slider or a switch, which a swipe right moves.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var current = touch.view
        while let candidate = current, candidate !== gesture.view {
            if candidate is UISlider || candidate is UISwitch { return false }
            current = candidate.superview
        }
        return true
    }

    /// The pages' scroll views wait for it to fail, as they do for the system's swipe back.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other.view is UIScrollView
    }
}

/// The pages' slide over the tabs and off them (C78), drawn as UIKit's push and pop: the page comes in from the
/// right edge with its shadow while the tabs move a third of the way left under a dimming, and goes back the
/// same way; under the finger, it follows it.
final class OverTabsSlide: NSObject, UIViewControllerAnimatedTransitioning {
    private let isOpening: Bool
    private weak var tabs: UIView?
    private let ended: (Bool) -> Void

    init(isOpening: Bool, tabs: UIView?, ended: @escaping (Bool) -> Void) {
        self.isOpening = isOpening
        self.tabs = tabs
        self.ended = ended
    }

    func transitionDuration(using context: (any UIViewControllerContextTransitioning)?) -> TimeInterval { 0.5 }

    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        MainActor.assumeIsolated { animator(context).startAnimation() }
    }

    /// One animator for the whole slide, the tabs too, which are outside the transition's container: under the
    /// finger, `UIPercentDrivenInteractiveTransition` moves it along (pausing the container alone wouldn't hold
    /// them), and when let go runs it on or back.
    func interruptibleAnimator(using context: any UIViewControllerContextTransitioning) -> any UIViewImplicitlyAnimating {
        MainActor.assumeIsolated { animator(context) }
    }

    private var made: UIViewPropertyAnimator?

    @MainActor
    private func animator(_ context: any UIViewControllerContextTransitioning) -> UIViewPropertyAnimator {
        if let made { return made }
        let duration = transitionDuration(using: context)
        // Under the finger: in step with it. Otherwise UIKit's push, a spring that doesn't overshoot.
        let animator = context.isInteractive
            ? UIViewPropertyAnimator(duration: duration, curve: .linear)
            : UIViewPropertyAnimator(duration: duration, dampingRatio: 1)
        made = animator
        let container = context.containerView
        guard let page = context.view(forKey: isOpening ? .to : .from) else {
            animator.addCompletion { [ended] _ in
                context.completeTransition(!context.transitionWasCancelled)
                ended(!context.transitionWasCancelled)
            }
            return animator
        }
        let width = container.bounds.width
        let aside = CGAffineTransform(translationX: width, y: 0)
        let under = CGAffineTransform(translationX: -width * 0.3, y: 0)
        let dimming = UIView(frame: container.bounds)
        dimming.backgroundColor = UIColor.black.withAlphaComponent(0.1)
        dimming.isUserInteractionEnabled = false
        container.insertSubview(dimming, at: 0)
        if isOpening, let opened = context.viewController(forKey: .to) {
            page.frame = context.finalFrame(for: opened)
            container.addSubview(page)
        }
        page.layer.shadowColor = UIColor.black.cgColor
        page.layer.shadowOpacity = 0.15
        page.layer.shadowRadius = 10
        page.layer.shadowOffset = .zero
        page.layer.shadowPath = UIBezierPath(rect: page.bounds).cgPath
        page.transform = isOpening ? aside : .identity
        tabs?.transform = isOpening ? .identity : under
        dimming.alpha = isOpening ? 0 : 1
        animator.addAnimations { [tabs, isOpening] in
            page.transform = isOpening ? .identity : aside
            tabs?.transform = isOpening ? under : .identity
            dimming.alpha = isOpening ? 1 : 0
        }
        animator.addCompletion { [tabs, ended] _ in
            let isComplete = !context.transitionWasCancelled
            page.transform = .identity
            page.layer.shadowOpacity = 0
            tabs?.transform = .identity
            dimming.removeFromSuperview()
            context.completeTransition(isComplete)
            ended(isComplete)
        }
        return animator
    }
}

/// The pages over the tabs: a stack of their own, the first page with a back button that closes them.
struct OverTabsPages: View {
    let first: LibraryRoute
    @Binding var above: [OverTabsPage]
    let close: () -> Void
    @Environment(\.hingePosture) private var hinge

    /// C104 (C103's leftover, Settings' Back button beside the player): on the Duo Settings draws its Back button
    /// itself, at the top of its column of tabs (`SettingsView`), where the system stands it in the strip. The bar's
    /// own jumped between the strip and the page's top left as split view opened or closed beside Settings (the
    /// bar's change of kind); the column's rides with Settings' edge.
    private var drawsOwnBack: Bool { first == .settings && SettingsView.usesColumn(hinge: hinge) }

    var body: some View {
        NavigationStack(path: $above) {
            RouteDestination(route: first, overTabs: true)
                .navigationBarBackButtonHidden()
                .toolbar {
                    if !drawsOwnBack {
                        ToolbarItem(placement: .topBarLeading) {
                            // Drawn as the system's back button is: the primary colour, not the accent.
                            Button("Back", systemImage: "chevron.backward", action: close)
                                .accessibilityIdentifier("BackButton")
                                .tint(.primary)
                        }
                    }
                }
                .environment(\.closeOverTabs, close)
                .navigationDestination(for: OverTabsPage.self) { RouteDestination(route: $0.route, overTabs: true) }
        }
        // What the tabs give their pages (`MainTabView`), and the toasts, above the home indicator here.
        .scrollDismissesKeyboard(.immediately)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .showsToasts()
    }
}

/// What the app and `MainTabView` put in the environment, handed to the hosting controllers inside
/// `OverTabsStack` (C78). Handing them the whole environment as one value (`.environment(\.self, …)`) took
/// every tab view under it out of the accessibility tree (XCUITest and VoiceOver found nothing), so the values
/// go one by one. **A model put in the environment above the tabs must be added here too,** or a page under
/// the tabs that reads it stops the app.
struct HandedEnvironment: ViewModifier {
    // The app's (`NavinxApp`).
    let account: AccountModel
    let toasts: ToastCenter
    let player: PlayerModel
    let recommendations: RecommendationModel
    let downloads: DownloadModel
    let smartDownloads: SmartDownloads
    let importOffer: ImportOffer
    let appearance: AppearanceModel
    let network: NetworkMonitor
    let navigator: AppNavigator
    let levelMeter: LevelMeter?
    // `MainTabView`'s.
    let library: LibraryModel
    let hub: HubModel
    let pinnedPlaylists: PinnedPlaylistsModel
    let duoChrome: DuoChrome
    let songSheets: SongSheets
    let playlistSheets: PlaylistSheets
    let sideInsets: SideInsets
    let hinge: HingePosture
    let openLibraryRoute: (LibraryRoute) -> Void
    let openOverTabs: (LibraryRoute) -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.openLibraryRoute, openLibraryRoute)
            .environment(\.openOverTabs, openOverTabs)
            .environment(\.sideInsets, sideInsets)
            .environment(\.hingePosture, hinge)
            .environment(\.levelMeter, levelMeter)
            .environment(library)
            .environment(hub)
            .environment(pinnedPlaylists)
            .environment(duoChrome)
            .environment(songSheets)
            .environment(playlistSheets)
            .environment(account)
            .environment(toasts)
            .environment(player)
            .environment(recommendations)
            .environment(downloads)
            .environment(smartDownloads)
            .environment(importOffer)
            .environment(appearance)
            .environment(network)
            .environment(navigator)
            // The accent (`appAppearance`).
            .tint(appearance.accent.color)
    }
}

