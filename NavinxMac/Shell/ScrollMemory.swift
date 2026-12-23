import AppKit

/// Going Back (or Forward) to a page puts its scroll back where it was (M6, D325). M4 dropped SwiftUI's stack (it
/// lost pushes), so every place's page is made again when it comes back, and it loads again; this keeps each step's
/// scroll offset and puts it back once the page has grown tall enough again.
///
/// It works on the AppKit scroll view under the page, whatever SwiftUI drew it with (a `ScrollView`, a `List` or a
/// `Table` are all `NSScrollView`s on a Mac): the largest one that scrolls up and down in the split view's content
/// column. Kept per step (`WindowNavigation.Place.stamp`), not per page: the same album opened twice is two steps.
@MainActor
final class ScrollMemory {
    weak var window: NSWindow?
    private var offsets: [Int: CGFloat] = [:]
    /// The scroll view the last page left, so the put-back waits for the new page's.
    private weak var leftScrollView: NSScrollView?
    private var restoring: Task<Void, Never>?

    /// How long a page may take to load again before its position is given up (as far down as it goes).
    static let patience: Duration = .seconds(4)

    /// The page shown is about to give way: its offset is kept under its step.
    func save(stamp: Int) {
        restoring?.cancel()
        guard let scrollView = pageScrollView() else { return }
        leftScrollView = scrollView
        let top = -scrollView.contentInsets.top
        let offset = scrollView.contentView.bounds.origin.y
        offsets[stamp] = offset > top + 1 ? offset : nil
    }

    /// A step come back: its offset, once the new page's scroll view is there and tall enough.
    func restore(stamp: Int) {
        restoring?.cancel()
        guard let offset = offsets[stamp] else { return }
        restoring = Task { [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now + Self.patience
            try? await Task.sleep(for: .milliseconds(120))
            while !Task.isCancelled {
                guard let self else { return }
                if let scrollView = self.pageScrollView(), scrollView !== self.leftScrollView,
                   let document = scrollView.documentView {
                    let room = document.frame.height - scrollView.contentView.bounds.height
                    if room >= offset || clock.now >= deadline {
                        let target = min(offset, max(room, -scrollView.contentInsets.top))
                        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: target))
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                        #if DEBUG
                        PartsCheck.note("scroll put back to \(Int(target)) of \(Int(offset)) asked")
                        #endif
                        return
                    }
                } else if clock.now >= deadline {
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// The page's own scroll view: the largest one that scrolls up and down in the window's content column (the
    /// split view's second part; the sidebar is its first, the right-hand pane its last).
    func pageScrollView() -> NSScrollView? {
        guard let content = window?.contentView, let split = Self.firstSplitView(in: content) else { return nil }
        let parts = split.arrangedSubviews
        guard parts.count >= 2 else { return nil }
        var best: NSScrollView?
        Self.visit(parts[1]) { view in
            guard let scrollView = view as? NSScrollView, !scrollView.isHidden, scrollView.hasVerticalScroller
                    || (scrollView.documentView?.frame.height ?? 0) > scrollView.contentView.bounds.height + 1 else { return }
            let area = scrollView.frame.width * scrollView.frame.height
            if area > (best.map { $0.frame.width * $0.frame.height } ?? 0) { best = scrollView }
        }
        return best
    }

    private static func firstSplitView(in view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView, split.arrangedSubviews.count >= 2 { return split }
        for child in view.subviews {
            if let found = firstSplitView(in: child) { return found }
        }
        return nil
    }

    private static func visit(_ view: NSView, _ body: (NSView) -> Void) {
        body(view)
        for child in view.subviews { visit(child, body) }
    }
}
