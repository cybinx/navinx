#if DEBUG
import AppCore
import AppKit
import SwiftUI

/// M9's one check (debug builds only, with `-SettingsCheck`): the Settings window opens from Navinx › Settings…
/// and from Cmd-, (M13: the sidebar's Settings row is gone, D350). Counts, states and the app's own menu titles
/// only; then the app quits. (Drawing the window to a file with `cacheDisplay` misses SwiftUI's content: no use.)
@MainActor
enum SettingsCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-SettingsCheck") }

    struct Window {
        let navigation: WindowNavigation
        let account: AccountModel
        let openSettings: OpenSettingsAction
        let mainWindow: () -> NSWindow?
    }

    private static var hasRun = false

    static func note(_ line: String) {
        print("SettingsCheck \(line)")
        fflush(stdout)
    }

    static func runIfAsked(_ window: Window) {
        guard isAsked, !hasRun else { return }
        hasRun = true
        Task { await run(window) }
    }

    private static var settingsWindows: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }
    }

    private static func closeSettings() async {
        for settings in settingsWindows { settings.close() }
        try? await Task.sleep(for: .milliseconds(600))
    }

    private static func run(_ window: Window) async {
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        NSApp.activate(ignoringOtherApps: true)
        window.mainWindow()?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .seconds(2))
        await closeSettings()
        note("accent \(AppearanceModel.shared.accent.rawValue), chosen before \(UserDefaults.standard.string(forKey: AppearanceModel.accentKey) != nil)")

        // Navinx › Settings… (the app menu is the menu bar's first).
        let appMenu = NSApp.mainMenu?.items.first?.submenu
        let index = appMenu?.items.firstIndex { $0.title.hasPrefix("Settings") }
        if let appMenu, let index {
            let item = appMenu.items[index]
            note("app menu item \"\(item.title)\", shortcut cmd-\(item.keyEquivalent), enabled \(item.isEnabled)")
            appMenu.performActionForItem(at: index)
            try? await Task.sleep(for: .seconds(1.5))
            note("from the app menu: Settings windows \(settingsWindows.count)")
        } else {
            note("app menu: no Settings item")
        }
        await closeSettings()

        // Cmd-, as a key press through the menu bar.
        window.mainWindow()?.makeKeyAndOrderFront(nil)
        if let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.mainWindow()?.windowNumber ?? 0, context: nil,
            characters: ",", charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43
        ) {
            let handled = NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
            try? await Task.sleep(for: .seconds(1.5))
            note("cmd-, handled \(handled): Settings windows \(settingsWindows.count)")
        }
        await closeSettings()

        // The same window through the environment's action (the toolbar-less way the other pages use).
        window.openSettings()
        try? await Task.sleep(for: .seconds(1.5))
        note("from openSettings: Settings windows \(settingsWindows.count)")
        // The sliders (D332): no AppKit slider (with its knob) left in the main window or Settings' first pane.
        note("AppKit sliders: main window \(sliders(in: window.mainWindow()?.contentView)), Settings \(settingsWindows.map { sliders(in: $0.contentView) }.reduce(0, +))")
        await closeSettings()

        exit(0)
    }

    private static func sliders(in view: NSView?) -> Int {
        guard let view else { return 0 }
        return (view is NSSlider ? 1 : 0) + view.subviews.map { sliders(in: $0) }.reduce(0, +)
    }
}
#endif
