import SwiftUI

/// How far a tab name too long for Settings' column slides, and where it stands at a moment (D277):
/// a pause, a slow steady move to show the end, a pause there, the move back, and again.
nonisolated struct NameSlide: Equatable {
    /// Points a second: slow enough to read along.
    static let speed: CGFloat = 24
    /// The pause before the first move and at each end.
    static let pause: Double = 1.5

    /// How far the name moves to show its end; 0 when it fits.
    let distance: CGFloat

    init(nameWidth: CGFloat, room: CGFloat) {
        let over = nameWidth - room
        // Half a point over is rounding, not a cut-off name.
        distance = over > 0.5 ? over.rounded(.up) : 0
    }

    var slides: Bool { distance > 0 }

    /// One way's move, in seconds.
    var travel: Double { Double(distance / Self.speed) }

    /// Pause, out, pause, back.
    var cycle: Double { 2 * (Self.pause + travel) }

    /// The name's offset `elapsed` seconds after it was shown: 0 at rest, `-distance` at the far end.
    func offset(after elapsed: Double) -> CGFloat {
        guard slides, elapsed > 0 else { return 0 }
        let t = elapsed.truncatingRemainder(dividingBy: cycle)
        let pause = Self.pause
        if t < pause { return 0 }
        if t < pause + travel { return -CGFloat(t - pause) * Self.speed }
        if t < 2 * pause + travel { return -distance }
        return -distance + CGFloat(t - 2 * pause - travel) * Self.speed
    }
}

/// A tab's name in Settings' column (D277): a name that fits stands still; one that doesn't slides
/// slowly side to side within its room, or, under Reduce Motion, is cut off with an ellipsis.
/// VoiceOver reads the whole name either way.
struct SlidingTabName: View {
    let text: String
    let font: Font
    /// Where a name that fits stands in its room (C104: in the middle under its icon, in the strip's column).
    var alignment: Alignment = .leading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nameWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var shownAt = Date.now

    private var slide: NameSlide { NameSlide(nameWidth: nameWidth, room: room) }
    private var moves: Bool { slide.slides && !reduceMotion }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(moves ? 0 : 1)
            .frame(maxWidth: .infinity, alignment: alignment)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .background(alignment: .leading) {
                Text(text)
                    .font(font)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { nameWidth = $0 }
            }
            .overlay(alignment: .leading) {
                if moves {
                    TimelineView(.animation(minimumInterval: 1.0 / 60)) { context in
                        Text(text)
                            .font(font)
                            .fixedSize()
                            .offset(x: slide.offset(after: context.date.timeIntervalSince(shownAt)))
                    }
                    .accessibilityHidden(true)
                }
            }
            .clipped()
            .onChange(of: slide) { shownAt = .now }
    }
}
