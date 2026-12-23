import AppCore
import HubKit
import SwiftUI

/// The server's own tab (C27, D106; the iPhone's `HubTabView`): the root screen the server sent, the screens its
/// actions push (on the hub's own path; the window's Back pops them first), and its sheets. The pieces are the
/// iPhone's (`Hub/HubView.swift`, `HubParts.swift`, `HubPieces.swift`, shared), laid out at a readable width in
/// a wide window (plan, Open question 4) over the backdrop that fills it. Cmd-R reloads (the iPhone's pull).
struct ServerTabPage: View {
    @Environment(HubModel.self) private var model

    /// The phone-width screens' widest (the iPhone Pro Max's width, a little more).
    static let readableWidth: CGFloat = 640

    var body: some View {
        @Bindable var model = model
        ZStack {
            if case .screen(let id)? = model.path.last, let page = model.page(id) {
                HubPageView(page: page, isRoot: false).id(id)
            } else if let root = model.root {
                HubPageView(page: root, isRoot: true)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .contentMargins(.horizontal, max((width - Self.readableWidth) / 2, 0), for: .scrollContent)
        .onChange(of: model.path) { model.pathChanged() }
        .background { RefreshKey { Task { await model.reload() } } }
        .sheet(item: $model.sheet) { page in
            HubSheetView(page: page).hubSheetChrome(page)
        }
        .task(id: model.root?.screen.id) {
            pageNote("server tab: root \(model.root != nil), sections \(model.root?.screen.sections.count ?? 0), path \(model.path.count)")
        }
    }

    @State private var width: CGFloat = 0
}
