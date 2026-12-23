import Foundation

/// Navinx's public pages (D181): the privacy policy Apple wants linked in the app, and help. About's
/// two rows and the sign-in screen's two links (C54) open the same addresses, in the browser.
public nonisolated enum PublicPages: Sendable {
    public static let privacyPolicy = URL(string: "https://cybinx.github.io/navinx/privacy/")!
    public static let support = URL(string: "https://cybinx.github.io/navinx/support/")!
    /// Setting up the server's add-ons, and what each needs from which version (N83, D310): Settings › Server.
    public static let addOnSetup = URL(string: "https://cybinx.github.io/navinx/addons/setup/")!
}
