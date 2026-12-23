import AppCore
import SwiftUI

/// Flutter `SettingsScreen` (`lib/screens/settings/settings_screen.dart`): the title on the left, a
/// scrolling strip of tabs under it, and one page per tab, which also swipe. Flutter's Android Auto
/// and Support tabs are left out (D63). Not in Flutter (D274): on the Duo the tabs stand in a column in the
/// strip down the display's far right edge, where the player's shuffle and repeat stand (D277, D278, D280 (7)),
/// and an Admin tab comes last for a Navidrome administrator.
struct SettingsView: View {
    nonisolated enum Page: String, CaseIterable, Identifiable {
        case playback, storage, server, display, about, admin
        var id: Self { self }

        /// The tabs in their order: Admin only for a Navidrome administrator (D274).
        static func shown(isAdmin: Bool) -> [Page] {
            allCases.filter { $0 != .admin || isAdmin }
        }

        /// What the strip shows (D210): "Servers" and "Appearance" for the server and display pages.
        var title: String {
            switch self {
            case .playback: "Playback"
            case .storage: "Storage"
            case .server: "Servers"
            case .display: "Appearance"
            case .about: "About"
            case .admin: "Admin"
            }
        }

        /// Kept from the earlier titles ("settingsTab-Server", "settingsTab-Display"): the UI tests find
        /// the pages by these.
        var identifier: String { "settingsTab-\(rawValue.capitalized)" }

        var systemImage: String {
            switch self {
            case .playback: "waveform"
            case .storage: "internaldrive"
            case .server: "server.rack"
            case .display: "circle.lefthalf.filled"
            case .about: "questionmark.circle"
            case .admin: "person.badge.key"
            }
        }
    }

    /// The iPhone Duo (a hinge reported), on either display, upright or turned, and beside the open
    /// player too: the tabs in a column (D274, D278). Other iPhones keep the strip.
    static func usesColumn(hinge: HingePosture) -> Bool {
        hinge != .none
    }

    @Environment(AccountModel.self) private var account
    @Environment(\.hingePosture) private var hinge
    /// The window's strip (the tabs' root reads it, `MainTabView`).
    @Environment(\.sideInsets) private var sideInsets
    @Environment(\.closeOverTabs) private var closeOverTabs
    @State private var page: Page = Self.firstPage
    @State private var isAdmin = false
    /// Settings' size with its side insets (its height the window's) and its own side insets (the strip, where
    /// Settings reaches into it): where the column stands (`SettingsColumnPlan`).
    @State private var size: CGSize = .zero
    @State private var ownInsets = SideInsets()
    /// A tab's height in the column (they're all one height): where its accent bar stands (C103).
    @State private var rowHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pages: [Page] { Page.shown(isAdmin: isAdmin) }

    /// Playback; in debug builds `-UITestSettingsPage <raw value>` opens another (a look at one page).
    static var firstPage: Page {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "UITestSettingsPage"), let page = Page(rawValue: name) { return page }
        #endif
        return .playback
    }

    #if DEBUG
    /// `-UITestAdmin YES|NO` (debug builds, for one look at the Admin tab without an administrator's login).
    static var adminStandIn: Bool? {
        UserDefaults.standard.object(forKey: "UITestAdmin") == nil ? nil : UserDefaults.standard.bool(forKey: "UITestAdmin")
    }
    #endif

    var body: some View {
        Group {
            if Self.usesColumn(hinge: hinge) {
                // C104 (D280 (7): the far right column, exactly where the player\'s loop and shuffle
                // controls sit): the column stands in the display's strip, under the clock and Settings' Back button,
                // and the pages keep the whole width left of it. (C93 to C102 stood it inside the pages' own width,
                // 128 to 168 pt of it, beside an empty strip.) Beside the open player Settings has no strip: the column
                // stands at its trailing edge, and goes with that edge into the strip as split view closes.
                let plan = SettingsColumnPlan.plan(
                    settings: size.width, ownLeading: ownInsets.leading, ownTrailing: ownInsets.trailing, strip: sideInsets.width
                )
                pageViews
                    .padding(.trailing, plan.reserved)
                    .safeAreaBar(edge: .top) {
                        PageTitle("Settings")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 6)
                    }
                    .overlay {
                        // Placed in Settings' whole frame, the strip and the top's bars included.
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                column(plan)
                                    .padding(.top, SettingsColumnPlan.top(height: size.height))
                                    .padding(.bottom, SettingsColumnPlan.foot(height: size.height))
                                    .offset(x: plan.leading)
                            }
                            // Back, over the column, where the system stands a strip's first button (C104).
                            .overlay(alignment: .topLeading) {
                                backButton
                                    .frame(width: plan.width)
                                    .padding(.top, SettingsColumnPlan.top(height: size.height) - SettingsColumnPlan.backRoom)
                                    .offset(x: plan.leading)
                            }
                            .ignoresSafeArea()
                    }
            } else {
                pageViews
                    .safeAreaBar(edge: .top) {
                        VStack(alignment: .leading, spacing: 0) {
                            PageTitle("Settings")
                            strip
                        }
                    }
            }
        }
        .background(Palette.background)
        .onGeometryChange(for: CGSize.self) { proxy in
            CGSize(width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing, height: proxy.size.height)
        } action: {
            // (The height is the window's: the column is placed in Settings' whole frame.)
            let window = UIKitTabBar.controller?.view.window?.bounds.size
            size = CGSize(width: $0.width, height: window?.height ?? $0.height)
        }
        .onGeometryChange(for: SideInsets.self) { proxy in
            SideInsets(leading: proxy.safeAreaInsets.leading, trailing: proxy.safeAreaInsets.trailing)
        } action: { ownInsets = $0 }
        .task(id: account.active) {
            #if DEBUG
            if let standIn = Self.adminStandIn { isAdmin = standIn; return }
            #endif
            isAdmin = await account.isAdmin()
        }
        .onChange(of: isAdmin) { if !pages.contains(page) { page = .playback } }
        // The title is drawn above the strip, not by the bar: the bar's own large title
        // (`.inlineLarge`, on its row under a pushed page's back button) didn't leave with the page
        // when it had a top `safeAreaBar`, but stayed over the page behind and faded out after the
        // pop (the C11 review). The name stays for the back button's history.
        .ownPageTitle("Settings")
    }

    /// Settings' own Back button on the Duo (C104), drawn as the strip's buttons are: a glass circle, the chevron in
    /// the primary colour.
    private var backButton: some View {
        Button {
            closeOverTabs?()
        } label: {
            Image(systemName: "chevron.backward")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: SettingsColumnPlan.backSize, height: SettingsColumnPlan.backSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .appGlass(in: .circle, interactive: true)
        .accessibilityLabel("Back")
        .accessibilityIdentifier("BackButton")
    }

    private var pageViews: some View {
        TabView(selection: $page) {
            ForEach(pages) { page in
                ScrollView {
                    content(page)
                        .padding(.top, 16)
                        .padding(.bottom, 40)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        switch page {
        case .playback: PlaybackSettingsPage()
        case .storage: StorageSettingsPage()
        case .server: ServerSettingsPage()
        case .display: DisplaySettingsPage()
        case .about: AboutSettingsPage()
        case .admin: AdminSettingsPage()
        }
    }

    /// Flutter's scrollable `TabBar`: icon over label, the selected one in the primary colour
    /// (black, or white in dark mode) with the accent's underline, the others grey (D72).
    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(pages) { item in
                        let isSelected = item == page
                        Button {
                            withAnimation(.snappy) { page = item }
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 17))
                                    .frame(height: 22)
                                Text(item.title)
                                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                            }
                            .foregroundStyle(isSelected ? Color.primary : Palette.secondaryText)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, 9)
                            .overlay(alignment: .bottom) {
                                if isSelected {
                                    Capsule()
                                        .fill(Palette.accent)
                                        .frame(height: 3)
                                        .padding(.horizontal, 12)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .id(item)
                        .accessibilityIdentifier(item.identifier)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 4)
            }
            .onChange(of: page) { withAnimation { proxy.scrollTo(page, anchor: .center) } }
            .onAppear { proxy.scrollTo(page, anchor: .center) }
        }
        // On the Duo the strip ends where the pages do, not under the clock (C17).
        .clippedToPages()
    }

    /// The strip stood on its end, in the Duo's own strip (D274, D277, D278, D280 (7)): the same tabs top to
    /// bottom, each its icon over its name, the selected one in the primary colour with the accent's bar on the edge
    /// facing the page. A name too long for the strip slides (`SlidingTabName`). In the middle of its room when it
    /// fits, as the player's rail stands; scrolling when it doesn't.
    private func column(_ plan: SettingsColumnPlan) -> some View {
        ViewThatFits(in: .vertical) {
            columnTabs(plan)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) { columnTabs(plan) }
                    .onChange(of: page) { withAnimation { proxy.scrollTo(page) } }
                    .onAppear { proxy.scrollTo(page) }
            }
        }
        .frame(width: plan.width)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private func columnTabs(_ plan: SettingsColumnPlan) -> some View {
        VStack(spacing: 0) {
            ForEach(pages) { item in
                let isSelected = item == page
                Button {
                    withAnimation(.snappy) { page = item }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.systemImage)
                            .font(.system(size: 17))
                            .frame(height: 22)
                        SlidingTabName(text: item.title, font: .system(size: 13, weight: isSelected ? .semibold : .regular), alignment: .center)
                    }
                    .foregroundStyle(isSelected ? Color.primary : Palette.secondaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .id(item)
                .accessibilityIdentifier(item.identifier)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        // C103: one accent bar, which slides from the tab left to the tab chosen, by a tap or a swipe of
        // the pages (a bar on each tab faded out on one and in on the other, filmed; the Duo's motion slides).
        .overlay(alignment: plan.pagesOnLeading ? .topLeading : .topTrailing) {
            if let index = pages.firstIndex(of: page), rowHeight > 20 {
                Capsule()
                    .fill(Palette.accent)
                    .frame(width: 3, height: rowHeight - 20)
                    .offset(y: CGFloat(index) * rowHeight + 10)
                    .animation(reduceMotion ? nil : .snappy, value: page)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Where Settings' column of tabs stands on the Duo (C104, D280 (7)): in the display's strip, the 84 pt down its far
/// edge that holds the clock, the toolbar's buttons and, in the player, shuffle and repeat. Settings' pages cover the
/// tabs' rail, so the strip under Settings' Back button is free for it.
nonisolated struct SettingsColumnPlan: Equatable, Sendable {
    /// The column's width: the strip's.
    var width: CGFloat
    /// How much of Settings' pages' width the column takes: none where the strip holds it, all of its width beside
    /// the open player (no strip there), and what isn't in the strip yet as split view opens or closes beside Settings.
    var reserved: CGFloat
    /// The column's leading edge from Settings' own (its side insets included).
    var leading: CGFloat
    /// The pages are on the column's leading side (the strip on the display's trailing edge).
    var pagesOnLeading = true

    /// The strip's width where the window reports none of its own (measured on both displays: 84 pt).
    static let standardWidth: CGFloat = 84
    /// The column's room in the strip, from the window's top and foot. Upright (both displays, 678 and 669 pt tall):
    /// from under the system's clock and Settings' Back button below it (179 to 217 pt down, measured on the cover
    /// display) to the foot. On the cover display turned (466 pt) the strip has Back at its top (to 73 pt) and the
    /// system's camera at its foot (from 392 pt, measured): between the two.
    static func top(height: CGFloat) -> CGFloat { height >= tallStrip ? 229 : 85 }
    /// Settings' own Back button: the strip's buttons' size (38 pt), 12 pt above the column.
    static let backSize: CGFloat = 38
    static let backRoom: CGFloat = 50
    static func foot(height: CGFloat) -> CGFloat { height >= tallStrip ? 20 : 82 }
    static let tallStrip: CGFloat = 600

    /// `settings`: Settings' width with its side insets. `ownLeading`, `ownTrailing`: its own side insets (the strip
    /// is one of them where Settings reaches into it). `strip`: the window's strip.
    static func plan(settings: CGFloat, ownLeading: CGFloat, ownTrailing: CGFloat, strip: CGFloat) -> SettingsColumnPlan {
        // The strip is Settings' own, on its trailing edge (upright, or turned with the strip on the right).
        if ownTrailing >= 60 {
            return SettingsColumnPlan(width: ownTrailing, reserved: 0, leading: settings - ownTrailing)
        }
        // On its leading edge (turned the other way).
        if ownLeading >= 60 {
            return SettingsColumnPlan(width: ownLeading, reserved: 0, leading: 0, pagesOnLeading: false)
        }
        // Beside the open player, or on its way to or from there. Settings' trailing edge is the player's leading
        // edge all the way (the app's frame follows it into the strip, C104 part 2): the column stands at that edge,
        // and the pages give it what room of its width isn't the strip's already.
        let width = strip >= 60 ? strip : standardWidth
        return SettingsColumnPlan(width: width, reserved: max(width - ownTrailing, 0), leading: settings - width)
    }
}
