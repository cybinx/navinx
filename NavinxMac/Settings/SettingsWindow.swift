import AppCore
import Observation
import SwiftUI

/// The signed-in window's per-account models, for the Settings window and the recap's window (other scenes,
/// outside the main window's environment): the server's tab (Servers' lights) and the library; and what those
/// scenes ask the main window to show (M6).
@MainActor @Observable
final class OpenAccount {
    var hub: HubModel?
    var library: LibraryModel?
    /// A page Settings opens in the main window (the import, Missing Music, Playlist Downloads: on the iPhone
    /// they're pushed over Settings; on a Mac they're pages of the window, Settings staying open).
    var requestedRoute: LibraryRoute?

    /// The request, once: the main window shows it.
    func takeRequestedRoute() -> LibraryRoute? {
        defer { requestedRoute = nil }
        return requestedRoute
    }
}

/// Settings' way to a page of the main window: the window comes back (or forward) and shows it.
struct OpenInMainWindow {
    let open: OpenAccount
    let openWindow: OpenWindowAction

    func callAsFunction(_ route: LibraryRoute) {
        open.requestedRoute = route
        openWindow(id: MainWindowScene.id)
    }
}

/// Settings (Cmd-,), its panes named as the iPhone's Settings tabs (D210) in their order; Admin only for a
/// Navidrome administrator (D274). No app icon and no Mobile Quality on a Mac (the plan, "Not on the Mac"). The
/// pages the iPhone pushes over Settings open in the main window (`OpenInMainWindow`); the Admin's own pages are
/// pushed inside its pane.
struct SettingsWindow: View {
    enum Pane: Hashable { case playback, storage, server, display, about, admin }

    #if DEBUG
    /// `-SettingsCheck` opens a pane by itself (M6's check).
    static var checkPane: Pane? { SettingsCheckPane.shared.pane }
    #endif

    @Environment(AccountModel.self) private var account
    @Environment(OpenAccount.self) private var open
    @State private var pane: Pane = .playback
    @State private var isAdmin = false

    var body: some View {
        TabView(selection: $pane) {
            Tab("Playback", systemImage: "waveform", value: .playback) { PlaybackPane().settingsPane() }
            Tab("Storage", systemImage: "internaldrive", value: .storage) { StoragePane().settingsPane() }
            Tab("Servers", systemImage: "server.rack", value: .server) {
                ServersPane().environment(open.hub ?? HubModel()).settingsPane()
            }
            Tab("Appearance", systemImage: "circle.lefthalf.filled", value: .display) { AppearancePane().settingsPane() }
            Tab("About", systemImage: "questionmark.circle", value: .about) { AboutPane().settingsPane() }
            if isAdmin {
                Tab("Admin", systemImage: "person.badge.key", value: .admin) { AdminPane() }
            }
        }
        .frame(width: 600, height: 640)
        #if DEBUG
        .onChange(of: Self.checkPane, initial: true) { if let shown = Self.checkPane { pane = shown } }
        #endif
        .task(id: account.active?.id) {
            #if DEBUG
            // `-AdminStandIn` (M6's check): the Admin pane for an account that isn't an administrator, as the
            // iPhone's `-UITestAdmin`; what it asks the server is read only, and refused.
            if ProcessInfo.processInfo.arguments.contains("-AdminStandIn") { isAdmin = true; return }
            #endif
            isAdmin = await account.isAdmin()
        }
        .onChange(of: isAdmin) { if !isAdmin, pane == .admin { pane = .playback } }
    }
}

extension View {
    /// A pane's cards in a scrolling column on the iPhone's page colour.
    func settingsPane() -> some View {
        ScrollView {
            self
                .padding(.vertical, 20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }
}

#if DEBUG
/// The pane M6's `-SettingsCheck` asks the Settings window to show.
@MainActor @Observable
final class SettingsCheckPane {
    static let shared = SettingsCheckPane()
    var pane: SettingsWindow.Pane?
}
#endif
