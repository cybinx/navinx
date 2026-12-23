import AppCore
import AppKit
import PlaybackKit
import SwiftUI

/// The Mac app (M3, D311): one main window (Apple Music's layout) and Settings (Cmd-,), over the models the
/// iPhone app makes, from `AppCore`'s factory.
@main
struct NavinxMacApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: MacAppDelegate
    @State private var models: AppModels
    @State private var openAccount: OpenAccount
    /// The playing song's lyrics, for every window that shows them (M5).
    @State private var lyrics = LyricsFeed()
    /// Settings › Appearance's "Show in Menu Bar" (M7, on by default).
    @AppStorage(MenuBarPlayer.shownKey) private var showsMenuBarItem = true

    init() {
        #if DEBUG
        KeychainSelfCheck.runIfAsked()
        #endif
        // A server that stops answering while signed in switches to the downloads by itself (C73).
        let account = AccountModel(devices: .live, dropTiming: .standard)
        // Spotlight's index and Siri's lists, with the App Intents entities (shared with the iPhone's target, M7);
        // the shared models reach them through these, as on the iPhone.
        SpotlightHooks.refresh = { SpotlightIndex.refresh(profileID: $0, account: $1) }
        SpotlightHooks.serverChanged = { SpotlightIndex.serverChanged() }
        // Every model, joined as on the iPhone, by `AppCore`'s factory (M2).
        let models = AppModels(account: account)
        let appearance = models.appearance
        appearance.applyToWindows = { [unowned appearance] in AppearanceModel.applyToAppKit(appearance) }
        let openAccount = OpenAccount()
        _openAccount = State(initialValue: openAccount)
        _models = State(initialValue: models)
        MacAppDelegate.player = models.player
        // A page asked from a link, Spotlight, Shortcuts or the Dock while the main window is closed opens it.
        MainWindowOpener.shared.watch(models.navigator)
        #if DEBUG
        SignInCheck.runIfAsked(models: models, openAccount: openAccount)
        #endif
    }

    var body: some Scene {
        Window("Navinx", id: MainWindowScene.id) {
            RootView()
                .frame(minWidth: 900, minHeight: 600)
                .appModels(models, openAccount: openAccount, lyrics: lyrics)
        }
        .defaultSize(width: 1240, height: 800)
        .windowResizability(.contentMinSize)
        // Window › Navinx (SwiftUI lists the scene there).
        .keyboardShortcut("0", modifiers: .command)
        .commands {
            // The menu bar's menus and their shortcuts (M7); one main window, so File has no New Window.
            NavinxCommands(models: models)
        }

        // The mini player (M5): its own small window; closing it, or the main window, leaves the music playing.
        Window("Mini Player", id: MiniPlayerWindow.id) {
            MiniPlayerView()
                .appModels(models, openAccount: openAccount, lyrics: lyrics)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)
        // Window › Mini Player (Apple Music's place and shortcut for it).
        .keyboardShortcut("m", modifiers: [.command, .option])

        Settings {
            SettingsWindow()
                .appModels(models, openAccount: openAccount, lyrics: lyrics)
        }

        // The menu bar item (M7, the owner's first-version extra): the playing song and its controls.
        MenuBarExtra(isInserted: $showsMenuBarItem) {
            MenuBarPlayer()
                .appModels(models, openAccount: openAccount, lyrics: lyrics)
        } label: {
            Image(nsImage: MenuBarPlayer.icon)
                .accessibilityLabel("Navinx")
        }
        .menuBarExtraStyle(.window)
        .onChange(of: showsMenuBarItem) { systemNote("menu bar item setting now \(showsMenuBarItem)") }

        // Navinx Playback, the yearly recap (M6): its own window, from Home's banner and Settings › About.
        Window("Navinx Playback", id: RecapWindow.id) {
            RecapWindow()
                .appModels(models, openAccount: openAccount, lyrics: lyrics)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 440, height: 820)
        .defaultPosition(.center)
    }
}

/// The main window's scene.
enum MainWindowScene {
    static let id = "main"
}

/// Closing the window leaves the app (and the music) running, as Apple Music does; Cmd-Q quits. The Dock icon
/// brings the window back and has the player's menu (M7).
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// The app's player, for the Dock's menu and Space (set at launch).
    static var player: PlayerModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let player = Self.player { SpaceBarPlayback.shared.start(player: player) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon while the main window is closed (only the mini player, or nothing, on screen):
    /// the main window again.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !MainWindowOpener.shared.isMainWindowShown else { return true }
        MainWindowOpener.shared.open()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        Self.player.map { DockMenu.make(player: $0) }
    }
}

extension View {
    /// The app's models in a scene's environment, its accent as the tint, its theme on the app.
    func appModels(_ models: AppModels, openAccount: OpenAccount, lyrics: LyricsFeed) -> some View {
        environment(models.account)
            .environment(lyrics)
            .environment(models.toasts)
            .environment(models.player)
            .environment(models.recommendations)
            .environment(models.downloads)
            .environment(models.smartDownloads)
            .environment(models.importOffer)
            .environment(models.appearance)
            .environment(models.network)
            .environment(models.navigator)
            .environment(openAccount)
            .environment(\.levelMeter, models.levels.meter)
            .tint(models.appearance.accent.color)
            .onAppear { models.appearance.applyToWindows() }
    }
}

extension AppearanceModel {
    /// The theme on the whole app (windows, menus, alerts, Settings); the accent is SwiftUI's tint at each root.
    static func applyToAppKit(_ appearance: AppearanceModel) {
        switch appearance.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
