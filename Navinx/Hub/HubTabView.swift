import AppCore
import HubKit
import SwiftUI

/// The server's own tab (C27, D106): its own stack, the root screen the server sent, pull to
/// refresh, and the sheets and pushed screens its actions open.
struct HubTabView: View {
    @Bindable var model: HubModel

    var body: some View {
        NavigationStack(path: $model.path) {
            Group {
                if let root = model.root {
                    HubPageView(page: root, isRoot: true).keepsBottomRoom()
                }
            }
            .navigationDestination(for: HubRoute.self) { route in
                switch route {
                case .library(let library):
                    RouteDestination(route: library)
                case .screen(let id):
                    // As `RouteDestination` does for the pages it shows: a stack's destinations don't inherit the root's.
                    if let page = model.page(id) { HubPageView(page: page, isRoot: false).keepsBottomRoom().expandsTabBarAtTop().shrinksTabBarBesidePlayer() }
                }
            }
        }
        .environment(\.openLibraryRoute) { model.path.append(.library($0)) }
        .onChange(of: model.path) { model.pathChanged() }
        .sheet(item: $model.sheet) { page in
            HubSheetView(page: page)
        }
    }
}
