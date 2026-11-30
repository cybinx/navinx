import SwiftUI

// Now playing on the iPhone Duo (C84). Both displays keep a strip down one side of the window (the cover
// display's 84 pt for the clock, the camera and the side rail; the inner display's on its trailing edge), and
// the player's secondary buttons (shuffle, repeat, the lyrics, the queue, AirPlay) stand there in a column,
// the rail, so the centre column keeps the cover, the title, the progress, the three transport buttons and the
// volume, and the cover gets the room the bottom row took. On the inner display the player has one more
// state: full screen (`DuoFullScreen`), the cover left of the hinge and the controls right of it, or, with the
// queue or the lyrics open, the column left of the hinge and the panel right of it.
//
// Every piece is placed by one layout (`DuoPlayerLayout`), so a change of arrangement inside an animation
// moves and resizes each piece from where it was to where it goes. The geometry is `DuoPlayerPlan`'s, kept
// apart so it can be tested.

/// A piece of the Duo's player page, placed by `DuoPlayerLayout`.
nonisolated enum DuoPlayerPiece: Hashable, Sendable {
    case art, pill, title, stars, progress, transport, volume, rail, aside
}

/// How the Duo's player page is arranged.
nonisolated enum DuoPlayerArrangement: Equatable, Sendable {
    /// One column: the cover over the title, progress, transport and volume (the cover display upright, the
    /// half beside the app).
    case column
    /// Side by side: the cover in the first part (left of the hinge on the inner display), the rest in the
    /// second (full screen alone; the cover display turned).
    case wide
    /// Full screen with the queue or the lyrics: the column left of the hinge, the panel right of it.
    case columnBesideAside
}

/// What the Duo's player page is laid out in.
nonisolated struct DuoPlayerShape: Equatable, Sendable {
    var size: CGSize
    var arrangement: DuoPlayerArrangement
    /// The side of the strip the rail stands in, and the strip's width.
    var railSide: HorizontalEdge
    var railWidth: CGFloat
    /// Room on the leading edge for the full-screen bar (the inner display), 0 without it.
    var barWidth: CGFloat = 0
    /// The hinge across the page, in its own coordinates (full screen on the inner display).
    var hinge: CGFloat?
    /// The safe area's bottom inset under the page.
    var bottomInset: CGFloat = 0
    /// The inner display's window width: the column is laid out as in the half right of the hinge, and side by
    /// side or beside the panel as over the whole display, whatever width the page has while it widens or narrows.
    /// Measured from the page's leading edge, which moves with the same spring, each piece then goes straight from
    /// where it was on the display to where it goes. Nil on the cover display.
    var displayWidth: CGFloat?

    /// This shape as `arrangement` lays it out.
    func arranged(_ arrangement: DuoPlayerArrangement) -> DuoPlayerShape {
        var shape = self
        shape.arrangement = arrangement
        guard let displayWidth else { return shape }
        let hinge = DuoSplit.hinge(in: CGSize(width: displayWidth, height: size.height))
        if arrangement == .column {
            shape.size.width = displayWidth - hinge
            shape.hinge = nil
        } else {
            shape.size.width = displayWidth
            shape.hinge = hinge
        }
        return shape
    }
}

nonisolated enum DuoPlayerPlan {
    /// The full-screen bar's room on the hinge's side of the page.
    static let barWidth: CGFloat = 24
    /// The rail's strip where the system keeps none (the inner display, if it has no inset there).
    static let ownRailWidth: CGFloat = 64
    /// The rail keeps below the system's camera, clock and Wi-Fi circle at the top of the strip (measured on
    /// the cover display: about 150 pt).
    static let railTop: CGFloat = 164

    /// The strip on one side and none on the other, 60 pt or more: the Duo's cover display (no iPhone has
    /// that; a phone turned has the same on both sides). Nil elsewhere.
    static func strip(leading: CGFloat, trailing: CGFloat) -> (side: HorizontalEdge, width: CGFloat)? {
        if trailing >= 60, leading < 1 { return (.trailing, trailing) }
        if leading >= 60, trailing < 1 { return (.leading, leading) }
        return nil
    }

    /// From the top of the page down to where the pieces start: under the grabber (16 pt down, 5 pt tall), the
    /// top bar's buttons gone from the player's page (C91, D273); a little higher on a short page.
    static func topBand(_ shape: DuoPlayerShape) -> CGFloat {
        isShort(shape) ? 24 : 30
    }

    static func isShort(_ shape: DuoPlayerShape) -> Bool { shape.size.height < 520 }

    static func bottomMargin(_ shape: DuoPlayerShape) -> CGFloat {
        shape.bottomInset > 0 ? 8 : (isShort(shape) ? 10 : 20)
    }

    /// The pieces' span across the page, the strip and the bar left out.
    static func content(_ shape: DuoPlayerShape) -> ClosedRange<CGFloat> {
        let minX = (shape.railSide == .leading ? shape.railWidth : 0) + shape.barWidth
        let maxX = shape.size.width - (shape.railSide == .trailing ? shape.railWidth : 0)
        return minX...max(maxX, minX)
    }

    /// Where the wide arrangement divides the cover from the controls: the hinge, or Flutter's 5 parts of 11
    /// (the cover display turned).
    static func divide(_ shape: DuoPlayerShape) -> CGFloat {
        let content = content(shape)
        if let hinge = shape.hinge { return min(max(hinge, content.lowerBound), content.upperBound) }
        return content.lowerBound + (content.upperBound - content.lowerBound) * 5 / 11
    }

    /// The column's span: all of the content, or the part left of the hinge beside the panel.
    static func column(_ shape: DuoPlayerShape) -> ClosedRange<CGFloat> {
        let content = content(shape)
        guard shape.arrangement == .columnBesideAside else { return content }
        return content.lowerBound...max(divide(shape), content.lowerBound)
    }

    /// The width the rows (title, stars, progress, transport, volume) are laid out in.
    static func rowWidth(_ shape: DuoPlayerShape) -> CGFloat {
        switch shape.arrangement {
        case .column, .columnBesideAside:
            let span = column(shape)
            let width = span.upperBound - span.lowerBound
            return max(width - 2 * rowInset(width), 0)
        case .wide:
            let width = content(shape).upperBound - divide(shape)
            return max(min(width - 2 * 24, 420), 0)
        }
    }

    /// The rows' margin in a column `width` wide (Flutter's 32, less on a narrow one).
    static func rowInset(_ width: CGFloat) -> CGFloat { width >= 360 ? 32 : 24 }

    /// How much of each arrangement a blend holds: `wide` from the column to side by side, `beside` from either to the
    /// column beside the panel. The weights add up to 1.
    static func weights(wide: CGFloat, beside: CGFloat) -> [(DuoPlayerArrangement, CGFloat)] {
        let wide = min(max(wide, 0), 1)
        let beside = min(max(beside, 0), 1)
        return [(.column, (1 - beside) * (1 - wide)), (.wide, (1 - beside) * wide), (.columnBesideAside, beside)]
    }

    /// The panel (queue or lyrics) beside the column: right of the hinge, up to the strip, the page's height.
    static func aside(_ shape: DuoPlayerShape) -> CGRect {
        let start = divide(shape)
        return CGRect(x: start, y: 0, width: max(content(shape).upperBound - start, 0), height: shape.size.height)
    }

    /// Each piece's frame in the page. `heights` are the rows' and the pill's heights at `rowWidth`; a piece
    /// missing from them isn't shown. `rail` is the rail's own size.
    static func frames(
        _ shape: DuoPlayerShape,
        heights: [DuoPlayerPiece: CGFloat],
        pillWidth: CGFloat = 0,
        rail: CGSize
    ) -> [DuoPlayerPiece: CGRect] {
        var frames: [DuoPlayerPiece: CGRect] = [:]
        let top = topBand(shape)
        let bottom = shape.size.height - bottomMargin(shape)
        let rowWidth = rowWidth(shape)
        let pill = heights[.pill].map { CGSize(width: min(pillWidth, rowWidth), height: $0) }
        let rows: [(DuoPlayerPiece, CGFloat)] = [(.title, 0), (.stars, 2), (.progress, 8), (.transport, 6), (.volume, 10)]
            .compactMap { piece, gap in heights[piece].map { _ in (piece, gap) } }

        switch shape.arrangement {
        case .column, .columnBesideAside:
            let span = column(shape)
            let rowX = span.lowerBound + (span.upperBound - span.lowerBound - rowWidth) / 2
            // The rows from the foot up.
            var y = bottom
            for (piece, gap) in rows.reversed() {
                let height = heights[piece] ?? 0
                y -= height
                frames[piece] = CGRect(x: rowX, y: y, width: rowWidth, height: height)
                y -= gap
            }
            y -= 10
            if let pill {
                y -= pill.height
                frames[.pill] = CGRect(x: rowX + (rowWidth - pill.width) / 2, y: y, width: pill.width, height: pill.height)
                y -= 6
            }
            // The cover takes what is left above, as big as the rows are wide at most.
            let side = max(min(rowWidth, y - top - 8), 0)
            frames[.art] = CGRect(x: rowX + (rowWidth - side) / 2, y: top + (y - top - side) / 2, width: side, height: side)
        case .wide:
            let content = content(shape)
            let divide = divide(shape)
            let artSpan = divide - content.lowerBound
            let pillRoom = pill.map { $0.height + 8 } ?? 0
            let side = max(min(artSpan - 2 * 24, bottom - top - pillRoom), 0)
            let artY = top + (bottom - top - pillRoom - side) / 2
            let artX = content.lowerBound + (artSpan - side) / 2
            frames[.art] = CGRect(x: artX, y: artY, width: side, height: side)
            if let pill {
                frames[.pill] = CGRect(x: artX + (side - pill.width) / 2, y: artY + side + 8, width: pill.width, height: pill.height)
            }
            // The rows in a block on the other side, in the middle of the height.
            let total = rows.reduce(0) { $0 + $1.1 + (heights[$1.0] ?? 0) }
            var y = top + max((bottom - top - total) / 2, 0)
            let rowX = divide + (content.upperBound - divide - rowWidth) / 2
            for (piece, gap) in rows {
                y += gap
                let height = heights[piece] ?? 0
                frames[piece] = CGRect(x: rowX, y: y, width: rowWidth, height: height)
                y += height
            }
        }

        // The rail in the middle of its strip, under the system's circle, up from the foot if it's short.
        let stripX = shape.railSide == .trailing ? shape.size.width - shape.railWidth : 0
        let railTop = min(railTop, max(bottom - rail.height, 0))
        let railY = railTop + max((bottom - railTop - rail.height) / 2, 0)
        frames[.rail] = CGRect(
            x: stripX + (shape.railWidth - rail.width) / 2,
            y: railY,
            width: rail.width,
            height: rail.height
        )
        frames[.aside] = aside(shape)
        return frames
    }
}

nonisolated private struct DuoPlayerPieceKey: LayoutValueKey {
    static let defaultValue: DuoPlayerPiece? = nil
}

extension View {
    /// Which piece of the Duo's player page this is (`DuoPlayerLayout`).
    func duoPlayerPiece(_ piece: DuoPlayerPiece) -> some View {
        layoutValue(key: DuoPlayerPieceKey.self, value: piece)
    }
}

/// Places the Duo's player pieces by `DuoPlayerPlan`. The arrangement is a blend, so a change of it animates
/// frame by frame: `wide` (0 a column, 1 side by side) and `beside` (1 the column beside the panel) are animated,
/// and each piece's frame is the arrangements' frames weighed by them. Laid out on every frame, it holds even
/// where the frames alone wouldn't be animated (the page sits in a scroll view that UIKit lays out, C84).
struct DuoPlayerLayout: Layout {
    var shape: DuoPlayerShape
    var wide: CGFloat
    var beside: CGFloat
    /// How far the panel is in (C89): 0 off the page's trailing edge, 1 in its place right of the hinge. It moves
    /// with `beside`, but on its own path (`DuoPanelSlide.frame`), so it slides rather than grows.
    var asideIn: CGFloat

    init(shape: DuoPlayerShape) {
        self.shape = shape
        wide = shape.arrangement == .column ? 0 : 1
        beside = shape.arrangement == .columnBesideAside ? 1 : 0
        asideIn = beside
    }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(wide, beside), asideIn) }
        set {
            wide = newValue.first.first
            beside = newValue.first.second
            asideIn = newValue.second
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var base = shape
        base.size = bounds.size
        let weights = DuoPlayerPlan.weights(wide: wide, beside: beside)
        var blended: [DuoPlayerPiece: CGRect] = [:]
        for (arrangement, weight) in weights where weight > 0.0001 {
            let frames = frames(base.arranged(arrangement), subviews: subviews)
            for (piece, frame) in frames {
                let sum = blended[piece] ?? .zero
                blended[piece] = CGRect(
                    x: sum.minX + frame.minX * weight,
                    y: sum.minY + frame.minY * weight,
                    width: sum.width + frame.width * weight,
                    height: sum.height + frame.height * weight
                )
            }
        }
        blended[.aside] = DuoAsideSlide.frame(
            open: DuoPlayerPlan.aside(base.arranged(.columnBesideAside)),
            asideIn: asideIn,
            pageWidth: bounds.width
        )
        for subview in subviews {
            guard let piece = subview[DuoPlayerPieceKey.self], let frame = blended[piece] else {
                subview.place(at: bounds.origin, proposal: .zero)
                continue
            }
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    /// The pieces' frames in one arrangement, the rows measured at its row width.
    private func frames(_ shape: DuoPlayerShape, subviews: Subviews) -> [DuoPlayerPiece: CGRect] {
        let rowWidth = DuoPlayerPlan.rowWidth(shape)
        var heights: [DuoPlayerPiece: CGFloat] = [:]
        var pillWidth: CGFloat = 0
        var rail = CGSize.zero
        for subview in subviews {
            guard let piece = subview[DuoPlayerPieceKey.self] else { continue }
            switch piece {
            case .art, .aside:
                continue
            case .rail:
                rail = subview.sizeThatFits(.unspecified)
            case .pill:
                let size = subview.sizeThatFits(ProposedViewSize(width: rowWidth, height: nil))
                heights[.pill] = size.height
                pillWidth = size.width
            default:
                heights[piece] = subview.sizeThatFits(ProposedViewSize(width: rowWidth, height: nil)).height
            }
        }
        return DuoPlayerPlan.frames(shape, heights: heights, pillWidth: pillWidth, rail: rail)
    }
}

/// The full-screen panel's slides (C89): in and out from the page's trailing edge, and the lyrics and the queue
/// side by side inside it.
nonisolated enum DuoAsideSlide {
    /// Where a panel all the way out is put: far off the page, so nothing of it shows on the swipe pages beside.
    static let parked: CGFloat = 10_000

    /// The panel's frame `panelIn` of the way from off the page's trailing edge to its `open` place.
    static func frame(open: CGRect, asideIn: CGFloat, pageWidth: CGFloat) -> CGRect {
        let way = min(max(asideIn, 0), 1)
        guard way > 0.0001 else { return open.offsetBy(dx: pageWidth - open.minX + parked, dy: 0) }
        return open.offsetBy(dx: (1 - way) * (pageWidth - open.minX), dy: 0)
    }

    /// The two pages' offsets in a panel `width` wide: the one showing at 0, the lyrics right of it or the queue
    /// left of it, so a switch slides them together.
    static func offsets(showsQueue: Bool, width: CGFloat) -> (lyrics: CGFloat, queue: CGFloat) {
        showsQueue ? (width, 0) : (0, -width)
    }
}

/// The player's place on the inner display (C84): the half right of the hinge, or all of it in full screen. Its
/// leading edge is animated frame by frame, and the page is told its area on each frame (`nowPlayingArea`), so the
/// page, its backdrop and its clip move together as it widens over the app or narrows back.
struct DuoPlayerReach: ViewModifier, Animatable {
    var start: CGFloat
    let window: CGSize
    /// The window's own leading inset, which the overlay already starts at.
    let insetLeading: CGFloat

    var animatableData: CGFloat {
        get { start }
        set { start = newValue }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.nowPlayingArea, CGRect(x: start, y: 0, width: window.width - start, height: window.height))
            // Over all of the display it reaches under the window's leading inset too, so nothing of the app shows.
            .padding(.leading, start - insetLeading)
    }
}

/// The inner display's full-screen player (C84): the player over the whole display, the app behind it, and the
/// queue or the lyrics in a panel right of the hinge. Kept while the player is open, songs changing; gone with
/// the close or a fold.
@MainActor @Observable
final class DuoFullScreen {
    enum Aside: Equatable { case lyrics, queue }

    private(set) var isOn = false
    private(set) var aside: Aside?

    /// Full screen, or back to the half; either way with no panel (full screen starts with the player alone).
    func set(_ isOn: Bool) {
        self.isOn = isOn
        aside = nil
    }

    /// Opens `panel`, closes it if it's the one open, or swaps the other one for it.
    func toggle(_ aside: Aside) {
        guard isOn else { return }
        self.aside = self.aside == aside ? nil : aside
    }

    func reset() {
        isOn = false
        aside = nil
    }

    /// A change of full screen or its panel: everything that moves in the app's spring; with Reduce Motion a
    /// cross-fade of the window, the change made under it at once. `completion` runs when it has settled.
    func change(reduceMotion: Bool, _ change: () -> Void, completion: (() -> Void)? = nil) {
        if reduceMotion {
            DuoSplitChrome.crossFade()
            withTransaction(\.disablesAnimations, true, change)
            completion?()
        } else {
            withAnimation(.spring(duration: 0.45, bounce: 0), completionCriteria: .logicallyComplete, change) {
                completion?()
            }
        }
    }

    /// The player's close (its chevron, a page opened from it): from full screen it first goes back to its half,
    /// the app with it, then closes beside the app as it always does; otherwise it closes at once.
    func close(reduceMotion: Bool, _ close: @escaping () -> Void) {
        guard isOn else { return close() }
        guard !reduceMotion else { return change(reduceMotion: true, { set(false) }, completion: close) }
        // C97: the close beside the app starts as the player reaches its half (the spring is 92% there at 0.3 s)
        // and carries on its way to the right, rather than once the spring has come to rest: filmed, the player
        // stood still in the half for 0.2 s between the two, a stop in the middle of one close.
        change(reduceMotion: false) { set(false) }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.handOverToClose))
            close()
        }
    }

    /// How long after full screen starts back to the half its close beside the app takes over.
    static let handOverToClose: Double = 0.3
}

/// The full-screen bar (C84): a grabber on the player's hinge-side edge on the inner display. A tap, or a drag
/// toward the app's side, puts the player over the whole display; in full screen a tap, or a drag back, returns
/// it to the half. It follows the finger a little while dragged.
/// What a drag on the full-screen bar does, chosen by its first movement (C97): beside the app, to the right it's the
/// swipe right that closes the player and down the pull down that closes it; otherwise (left, or in full screen) it
/// pulls the grabber toward full screen or back.
nonisolated enum BarDragWay: Equatable {
    case fullScreen, swipe, pullDown

    static func choose(dx: CGFloat, dy: CGFloat, isFullScreen: Bool, canSwipe: Bool, canPull: Bool) -> BarDragWay {
        guard !isFullScreen else { return .fullScreen }
        if dx > 0, dx >= abs(dy), canSwipe { return .swipe }
        if dy > abs(dx), canPull { return .pullDown }
        return .fullScreen
    }
}

/// Where the cover's song-change swipe doesn't start on the inner display (C91, D273): on the full-screen bar's touch
/// area or within `margin` of it, so a swipe meant for the bar that lands a little off it never skips a song.
nonisolated enum DuoBarZone {
    static let margin: CGFloat = 20

    static func covers(_ start: CGPoint, bar: CGRect?) -> Bool {
        guard let bar, bar.width > 0 else { return false }
        return bar.insetBy(dx: -margin, dy: -margin).contains(start)
    }
}

struct DuoFullScreenBar: View {
    let isOn: Bool
    let toggle: () -> Void
    /// Beside the app, a drag right on it closes the player as the swipe right does, and a drag down as the pull
    /// down does (C97, the owner: a swipe right from the middle grabber did nothing, since this area takes every
    /// drag that starts on it). Read when a drag starts: the page's host sets them as it appears.
    var opening: PlayerOpening? = nil
    private var closing: PlayerOpening.ClosingDrags? { opening?.closingDrags }

    /// The touch area: wider than the bar's room and most of the page's height (C91, D273: 32 x 200 was hard to
    /// hit). Only the grabber moves with a pull; the area stays put under the finger.
    static let touchWidth: CGFloat = 48
    static let touchHeight: CGFloat = 420

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pull: CGFloat = 0
    /// What the drag under way does, chosen by its first movement.
    @State private var way: BarDragWay?
    @GestureState private var isDragging = false

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.5))
            .frame(width: 5, height: 64)
            .shadow(color: .black.opacity(0.25), radius: 3)
            .offset(x: pull)
            .frame(width: DuoPlayerPlan.barWidth + 8)
            .frame(width: Self.touchWidth, alignment: .leading)
            .frame(maxHeight: Self.touchHeight)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            // In its area it wins (C91): the cover's swipe and the swipe right decline starts there (`DuoBarZone`,
            // `swipeGuards`), and this drag goes before the view's own gestures.
            .highPriorityGesture(
                // In the window's space: a swipe right moves the page, and this bar with it, under the finger.
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { value in
                        let dx = value.translation.width, dy = value.translation.height
                        if way == nil {
                            way = BarDragWay.choose(dx: dx, dy: dy, isFullScreen: isOn,
                                                    canSwipe: closing?.canSwipe() == true, canPull: closing?.canPull() == true)
                            if way == .swipe { closing?.swipeBegan() }
                        }
                        switch way {
                        case .swipe: closing?.swiped(dx)
                        case .pullDown: closing?.pulled(dy)
                        default:
                            // Only the way it would go: left from the half, right from full screen.
                            let reach = isOn ? max(dx, 0) : min(dx, 0)
                            pull = reach / (1 + abs(reach) / 40)
                        }
                    }
                    .onEnded { value in
                        let ended = way
                        way = nil
                        switch ended {
                        case .swipe: closing?.swipeEnded(value.velocity.width)
                        case .pullDown: closing?.pullEnded(value.velocity.height)
                        default:
                            let reach = value.predictedEndTranslation.width
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0)) { pull = 0 }
                            if isOn ? reach > 40 : reach < -40 { toggle() }
                        }
                    }
            )
            // A drag taken away (by the system) ends as let go without speed, so the page never stays mid-way.
            .onChange(of: isDragging) { _, dragging in
                guard !dragging, let ended = way else { return }
                way = nil
                switch ended {
                case .swipe: closing?.swipeEnded(0)
                case .pullDown: closing?.pullEnded(0)
                case .fullScreen:
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0)) { pull = 0 }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Full Screen Player")
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, toggle)
            .accessibilityIdentifier("nowPlayingFullScreenBar")
    }
}
