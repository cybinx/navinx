import SwiftUI

/// Now playing's safe area while the host moves it (C74). SwiftUI works a view's safe area out from where
/// it is drawn, its offset and scale included: pulled down, the page's own insets change (the top drops to
/// 0 at once, the bottom with the drag), which moved its top bar and cover and shrank its backdrop. So while
/// it is moved the page keeps the insets it had at rest, and what covers the safe area reaches it by those
/// insets instead of by `ignoresSafeArea`. At rest nothing is pinned and the page is laid out as before.
nonisolated enum NowPlayingRestInsets {
    /// Whether the page is drawn moved: the morph's drag as drawn this frame. Its scale and offset are
    /// identity only at 0 (the open and the chevron's close leave it at 0, and don't move the insets).
    static func isMoved(drag: CGFloat) -> Bool {
        drag != 0
    }

    /// The insets to hold while moved: the last ones measured at rest. Nil at rest, or before the page has
    /// been at rest once, when its own are used.
    static func pinned(rest: EdgeInsets?, isMoved: Bool) -> EdgeInsets? {
        isMoved ? rest : nil
    }

    /// The insets to lay the page out with.
    static func layout(live: EdgeInsets, pinned: EdgeInsets?) -> EdgeInsets {
        pinned ?? live
    }

    /// The safe-area edges a view covering `edges` still ignores itself: all of them, unless pinned.
    static func ignoredEdges(_ edges: Edge.Set, pinned: EdgeInsets?) -> Edge.Set {
        pinned == nil ? edges : []
    }

    /// How far past the page such a view reaches on its own: the pinned insets on `edges`, else nothing
    /// (`ignoresSafeArea` does it then).
    static func reach(_ edges: Edge.Set, pinned: EdgeInsets?) -> EdgeInsets {
        guard let pinned else { return EdgeInsets() }
        return EdgeInsets(
            top: edges.contains(.top) ? pinned.top : 0,
            leading: edges.contains(.leading) ? pinned.leading : 0,
            bottom: edges.contains(.bottom) ? pinned.bottom : 0,
            trailing: edges.contains(.trailing) ? pinned.trailing : 0
        )
    }
}

extension View {
    /// Runs under `edges` of the safe area as `ignoresSafeArea` does; while now playing is moved, by the
    /// insets it had at rest (C74).
    func nowPlayingCovers(_ regions: SafeAreaRegions = .all, edges: Edge.Set, pinned: EdgeInsets?) -> some View {
        let reach = NowPlayingRestInsets.reach(edges, pinned: pinned)
        return ignoresSafeArea(regions, edges: NowPlayingRestInsets.ignoredEdges(edges, pinned: pinned))
            .padding(EdgeInsets(top: -reach.top, leading: -reach.leading, bottom: -reach.bottom, trailing: -reach.trailing))
    }
}

extension EnvironmentValues {
    /// True while the host draws now playing moved (dragged, springing back, or closing from a drag).
    @Entry var nowPlayingIsMoved = false
}
