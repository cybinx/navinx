import AppCore
import SwiftUI

// The iPhone's ways of saying what the views it shares with the Mac (M4) do only on the iPhone; the Mac's are
// `NavinxMac/Common/PlatformModifiers.swift`, with the same names.
extension View {
    /// The server's pages' inline large title.
    func largeInlineTitle() -> some View {
        toolbarTitleDisplayMode(.inlineLarge)
    }

    /// The recap's full screen hides the status bar.
    func hidesStatusBar() -> some View {
        statusBarHidden()
    }

    /// A server field that takes an address: the URL keyboard and content type; never capitalised.
    func addressFieldTraits(isAddress: Bool) -> some View {
        keyboardType(isAddress ? .URL : .default)
            .textContentType(isAddress ? .URL : nil)
            .textInputAutocapitalization(.never)
    }

    /// A pushed page's or sheet's title on one line in the bar (M6: the Admin's and the import's sheets).
    func inlineNavigationTitle() -> some View {
        navigationBarTitleDisplayMode(.inline)
    }

    /// A field for a name, a key or an email: never capitalised; the email keyboard for an email (M6).
    func plainTextEntry(email: Bool = false) -> some View {
        keyboardType(email ? .emailAddress : .default)
            .textInputAutocapitalization(.never)
    }

    /// A sheet's size (New User, Remove User, the import's flow): the iPhone's sheet sizes itself; a Mac's needs one (M6).
    func sheetSize(width: CGFloat, height: CGFloat) -> some View { self }

    /// A server screen shown as a sheet: the iPhone's detents come from the server; a Mac's sheet gets its size
    /// and Done (M6, the Mac's `ServerSheetChrome`).
    func hubSheetChrome(_ page: HubPage) -> some View { self }

    /// The recap's keys on a Mac (arrows, Space); the iPhone has its taps (M6).
    func recapKeys(previous: @escaping () -> Void, next: @escaping () -> Void, hold: @escaping () -> Void) -> some View { self }
}
