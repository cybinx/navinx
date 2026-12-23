import AppCore
import HubKit
import SwiftUI

// The Mac's side of the iPhone's thin wrappers that shared views call (M4, the plan's "iOS-only modifiers get a
// thin wrapper"): the iPhone's are in `Navinx/Common/PlatformModifiers.swift` and `Navinx/Common/DuoLayout.swift`.
extension View {
    /// The server's pages: the window's own title (no large inline title on a Mac).
    func largeInlineTitle() -> some View { self }

    /// A server field that takes an address: no capitals or corrections to turn off on a Mac beyond the field's own.
    func addressFieldTraits(isAddress: Bool) -> some View { self }

    /// The recap: its window has no status bar to hide.
    func hidesStatusBar() -> some View { self }

    /// On the Duo a row stops at the side strip; a Mac has none.
    func clippedToPages() -> some View { self }

    /// A Mac's bar has one title size.
    func inlineNavigationTitle() -> some View { self }

    /// A Mac's fields don't capitalise or swap keyboards.
    func plainTextEntry(email: Bool = false) -> some View { self }

    /// A sheet at a size (a Mac's sheet doesn't size a form or a stack), a form in it grouped as a Mac's settings.
    func sheetSize(width: CGFloat, height: CGFloat) -> some View {
        formStyle(.grouped)
            .frame(width: width, height: height)
    }

    /// A server screen shown as a sheet: its height when it gives one (the iPhone's detents), a Done to close (a
    /// Mac's sheet has no swipe down).
    func hubSheetChrome(_ page: HubPage) -> some View {
        modifier(ServerSheetChrome(page: page))
    }

    /// The recap's keys: Left and Right go back and on, Space holds and lets go (the iPhone's long press).
    func recapKeys(previous: @escaping () -> Void, next: @escaping () -> Void, hold: @escaping () -> Void) -> some View {
        modifier(RecapKeys(previous: previous, next: next, hold: hold))
    }
}

/// The Mac's server sheet: 480 pt wide at the server's height (280–720 pt), Done at the foot (D319).
private struct ServerSheetChrome: ViewModifier {
    let page: HubPage
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 480, height: min(max(page.screen.sheetHeight ?? 520, 280), 720))
    }
}

/// The recap's story takes the keyboard when it opens (no focus ring), so its keys work at once.
private struct RecapKeys: ViewModifier {
    let previous: () -> Void
    let next: () -> Void
    let hold: () -> Void
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(.leftArrow) { previous(); return .handled }
            .onKeyPress(.rightArrow) { next(); return .handled }
            .onKeyPress(.space) { hold(); return .handled }
    }
}
