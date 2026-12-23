import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Flutter `ThickBarSlider`: the scrubber's thumb-less bar (the volume slider is the system's, C59). 6 pt
/// thick at rest, 12 pt while touched, in a 30 pt touch target. It tracks the finger itself while
/// dragging, so a parent that only acts on release still follows along.
///
/// On a Mac (M9, D332) it is every slider's look: the colours and sizes are given by the caller (the iPhone's
/// defaults unchanged), it also thickens under the pointer and while the keyboard brought focus to it (Tab), and the
/// arrow keys move it by `keyStep`. A click also gives it the keyboard (so the arrows work after it), but that focus
/// doesn't thicken it: it stays thin once the pointer has gone (M18).
struct BoldTrack: View {
    let value: Double
    let label: String
    var fill: Color = .white
    var track: Color = .white.opacity(0.3)
    var restHeight: CGFloat = 6
    var activeHeight: CGFloat = 12
    var targetHeight: CGFloat = 30
    /// A Mac's arrow keys: the fraction one press moves.
    var keyStep: Double = 0.05
    var onChanged: (Double) -> Void = { _ in }
    var onEnded: (Double) -> Void = { _ in }
    /// Another gesture took the touch over (the pages' scroll, the page's own drag down), so
    /// `onEnded` never comes. Given the last value dragged to.
    var onCancelled: (Double) -> Void = { _ in }

    @State private var dragValue: Double?
    /// Back to false when the drag ends and also when it's cancelled, which `onEnded` doesn't hear.
    @GestureState private var isTouching = false
    #if os(macOS)
    @State private var isHovering = false
    @FocusState private var isFocused: Bool
    /// The focus came from a key (Tab), not a click; until the focus goes or the bar is dragged.
    @State private var isKeyboardFocused = false
    @Environment(\.isEnabled) private var isEnabled
    #endif

    private var isActive: Bool {
        #if os(macOS)
        Self.isThick(dragging: dragValue != nil, enabled: isEnabled, hovering: isHovering, keyboardFocused: isKeyboardFocused)
        #else
        dragValue != nil
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let shown = min(max(dragValue ?? value, 0), 1)
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle().fill(fill).frame(width: proxy.size.width * shown)
            }
            .frame(height: isActive ? activeHeight : restHeight)
            .clipShape(.capsule)
            .animation(isActive ? .easeOut(duration: 0.2) : .easeInOut(duration: 0.2), value: isActive)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isTouching) { _, touching, _ in touching = true }
                    .onChanged { drag in
                        let new = Self.fraction(drag.location.x, width: proxy.size.width)
                        dragValue = new
                        #if os(macOS)
                        settleHover(at: drag.location, in: proxy.size)
                        isKeyboardFocused = false
                        #endif
                        onChanged(new)
                    }
                    .onEnded { drag in
                        dragValue = nil
                        #if os(macOS)
                        settleHover(at: drag.location, in: proxy.size)
                        #endif
                        onEnded(Self.fraction(drag.location.x, width: proxy.size.width))
                    }
            )
        }
        .frame(height: targetHeight)
        .onChange(of: isTouching) { _, touching in
            // Ended normally, `onEnded` has already let go of the value.
            guard !touching, let last = dragValue else { return }
            dragValue = nil
            onCancelled(last)
        }
        #if os(macOS)
        .onHover { isHovering = $0 }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onChange(of: isFocused) { _, focused in
            isKeyboardFocused = focused && NSApp.currentEvent?.type == .keyDown
        }
        .onKeyPress(.leftArrow) { step(by: -keyStep) }
        .onKeyPress(.downArrow) { step(by: -keyStep) }
        .onKeyPress(.rightArrow) { step(by: keyStep) }
        .onKeyPress(.upArrow) { step(by: keyStep) }
        #endif
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { value },
                    set: { new in
                        onChanged(new)
                        onEnded(new)
                    }
                ),
                in: 0...1
            ) {
                Text(label)
            }
        }
    }

    #if os(macOS)
    /// On a Mac: thick while dragged, or (enabled) under the pointer or focused by a key. A click's focus doesn't count.
    nonisolated static func isThick(dragging: Bool, enabled: Bool, hovering: Bool, keyboardFocused: Bool) -> Bool {
        dragging || (enabled && (hovering || keyboardFocused))
    }

    /// While a drag holds the mouse, the pointer's leaving (or coming back) can be missed: the drag's own place says
    /// whether it is over the bar, so a release outside leaves it thin and one inside keeps it thick.
    private func settleHover(at location: CGPoint, in size: CGSize) {
        isHovering = CGRect(origin: .zero, size: size).contains(location)
    }

    private func step(by amount: Double) -> KeyPress.Result {
        let new = min(max(value + amount, 0), 1)
        onChanged(new)
        onEnded(new)
        return .handled
    }
    #endif

    nonisolated static func fraction(_ x: CGFloat, width: CGFloat) -> Double {
        width > 0 ? min(max(x / width, 0), 1) : 0
    }
}
