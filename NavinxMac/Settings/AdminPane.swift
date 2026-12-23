import AppCore
import SwiftUI

/// Settings › Admin on a Mac (M6): the iPhone's Admin tab (`AdminSettingsPage`, `AdminUsersSection`,
/// `AdminDevicePages`, shared by membership): the server's waiting devices and invites, the users with New User
/// and Invite, a person's devices, a device's record with Rename and Revoke, Remove User, the History and the
/// shared Spotify key. A person, a device and the History are pushed inside the pane (the iPhone pushes them over
/// Settings); Back is the stack's.
struct AdminPane: View {
    @State private var path: [LibraryRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            AdminSettingsPage()
                .settingsPane()
                .navigationDestination(for: LibraryRoute.self) { route in
                    Group {
                        switch route {
                        case .adminPerson(let route): AdminPersonPage(route: route)
                        case .adminDevice(let route): AdminDevicePage(route: route)
                        case .adminHistory(let model): AdminHistoryPage(model: model)
                        default: EmptyView()
                        }
                    }
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.background)
                }
        }
        .environment(\.openLibraryRoute) { path.append($0) }
        #if DEBUG
        .task { pageNote("admin pane shown") }
        #endif
    }
}
