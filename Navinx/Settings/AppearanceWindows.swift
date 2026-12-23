import AppCore
import SwiftUI
import UIKit

// The iPhone's half of `AppearanceModel` (M2): its theme and accent on UIKit's windows. The model itself is
// `AppCore`'s, shared with the Mac.

extension AppearanceModel.Theme {
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }
}

extension AppearanceModel {
    /// The theme and the accent reach UIKit's own pieces too (alerts, menus, sheets), through the
    /// windows. Setting the windows' style, rather than `preferredColorScheme`, lets "System" follow
    /// the phone again straight away.
    static func applyToUIKitWindows(_ appearance: AppearanceModel) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows {
            window.overrideUserInterfaceStyle = appearance.theme.interfaceStyle
            window.tintColor = UIColor(appearance.accent.color)
        }
        // C104 (D280 (2)): on the Duo the app's own window has the page's background, so whatever a frame of split
        // view's motion leaves bare (a container narrower than the window for a frame) is the page's colour, never
        // the window's black. Only the window that holds the tabs: the scene's other windows are see-through overlays
        // (given a background, one of them covered the whole app: a blank screen as Settings opened, filmed). Phones
        // as in 1.1.
        if UIKitTabBar.isDuo, let window = UIKitTabBar.controller?.view.window {
            window.backgroundColor = UIColor(Palette.background)
            #if DEBUG
            if UITestHooks.paintsHosts {
                window.backgroundColor = .red
                window.rootViewController?.view.backgroundColor = .green
            }
            #endif
        }
    }
}

extension View {
    /// The root's appearance: the accent as the tint, and the theme on the windows.
    func appAppearance(_ appearance: AppearanceModel) -> some View {
        tint(appearance.accent.color)
            .onAppear { appearance.applyToWindows() }
            .task { appearance.applyToWindows() }
    }
}
