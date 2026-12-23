import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// What the models ask of the app's own state, one answer on the iPhone and the Mac (M2). Only the
/// questions the shared models ask; views ask their own platform directly.
public enum AppPresence {
    /// The app is in front: iOS's `applicationState == .active`; on the Mac, the active app.
    public static var isActive: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        NSApplication.shared.isActive
        #endif
    }

    /// A window is there to apply changes (iOS: a window scene connected; the car's scene isn't one). On
    /// the Mac: any window open, shown or in the Dock.
    public static var hasWindow: Bool {
        #if os(iOS)
        UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene }
        #else
        NSApplication.shared.windows.contains { $0.isVisible || $0.isMiniaturized }
        #endif
    }

    /// A window in front and taking input: iOS's foreground-active window scene; on the Mac, the active
    /// app with a window shown.
    public static var hasActiveWindow: Bool {
        #if os(iOS)
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.activationState == .foregroundActive }
        #else
        NSApplication.shared.isActive && NSApplication.shared.windows.contains(where: \.isVisible)
        #endif
    }

    /// False while the iPhone's protected files are locked (each lock; see `PlaybackConnection`). A Mac's
    /// data is there whenever the app runs.
    public static var isProtectedDataAvailable: Bool {
        #if os(iOS)
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }

    /// Posted when a window comes to the front: a scene's activation on iOS (check it with
    /// `isWindowActivation`), the app's on the Mac.
    public static var windowActivation: Notification.Name {
        #if os(iOS)
        UIScene.didActivateNotification
        #else
        NSApplication.didBecomeActiveNotification
        #endif
    }

    /// Whether a `windowActivation` note is a window's (iOS: a window scene, not the car's).
    public nonisolated static func isWindowActivation(_ note: Notification) -> Bool {
        #if os(iOS)
        note.object is UIWindowScene
        #else
        true
        #endif
    }
}
