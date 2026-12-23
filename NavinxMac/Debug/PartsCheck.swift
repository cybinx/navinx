#if DEBUG
import AppCore
import AppKit
import ImportKit
import MusicKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// M6's one check of what it added (debug builds only, with `-PartsCheck`; `-AdminStandIn` shows the Admin pane to
/// an account that isn't an administrator, reading only): Back's scroll, Settings' panes and their way to the main
/// window, the import's pages and the shared flow (matched against the server, nothing written), and the recap's
/// window. Counts and states only, never a name, an address or a key.
@MainActor
enum PartsCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-PartsCheck") }

    static func note(_ line: String) {
        guard isAsked else { return }
        print("PartsCheck \(line)")
        fflush(stdout)
    }

    struct Window {
        let navigation: WindowNavigation
        let library: LibraryModel
        let account: AccountModel
        let player: PlayerModel
        let openAccount: OpenAccount
        let openWindow: OpenWindowAction
        let openSettings: OpenSettingsAction
        let scrollMemory: ScrollMemory
    }

    private static var hasRun = false
    /// The result page's flow, to open it as Continue does.
    private static var flow: Binding<ImportFlowItem?>?

    static func runIfAsked(_ window: Window) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        while window.account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        try? await Task.sleep(for: .seconds(2))
        await window.library.loadLibraryIfNeeded()
        await scroll(window)
        await settings(window)
        await importPages(window)
        await recap(window)
        note("done")
    }

    // MARK: Back keeps the scroll

    private static func scroll(_ window: Window) async {
        for item in [SidebarItem.albums, .songs] {
            window.navigation.select(item)
            try? await Task.sleep(for: .seconds(4))
            guard let scrollView = window.scrollMemory.pageScrollView() else { note("\(item): no scroll view found"); continue }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1500))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            try? await Task.sleep(for: .milliseconds(500))
            let before = Int(scrollView.contentView.bounds.origin.y)
            guard let album = window.library.allAlbums.first else { return }
            window.navigation.open(.album(album))
            try? await Task.sleep(for: .seconds(3))
            window.navigation.goBack()
            try? await Task.sleep(for: .seconds(5))
            let after = window.scrollMemory.pageScrollView().map { Int($0.contentView.bounds.origin.y) }
            note("\(item): scrolled to \(before), after an album and Back \(after.map(String.init) ?? "none")")
        }
        // A sidebar item chosen again (a new step) starts at the top.
        window.navigation.select(.home)
        try? await Task.sleep(for: .seconds(2))
        window.navigation.select(.albums)
        try? await Task.sleep(for: .seconds(4))
        let fresh = window.scrollMemory.pageScrollView().map { Int($0.contentView.bounds.origin.y + $0.contentInsets.top) }
        note("albums chosen afresh: offset from the top \(fresh.map(String.init) ?? "none")")
    }

    // MARK: Settings

    private static func settings(_ window: Window) async {
        window.openSettings()
        try? await Task.sleep(for: .seconds(2))
        for pane in [SettingsWindow.Pane.storage, .server, .about, .admin] {
            SettingsCheckPane.shared.pane = pane
            try? await Task.sleep(for: .seconds(pane == .admin ? 6 : 3))
        }
        // Settings' rows that open a page of the main window.
        OpenInMainWindow(open: window.openAccount, openWindow: window.openWindow)(.playlistDownloads)
        try? await Task.sleep(for: .seconds(2))
        note("Settings' Playlist Downloads: shown in the main window \(window.navigation.path.last == .playlistDownloads)")
        OpenInMainWindow(open: window.openAccount, openWindow: window.openWindow)(.importMusic)
        try? await Task.sleep(for: .seconds(5))
        note("Settings' Import Music…: shown in the main window \(window.navigation.path.last == .importMusic)")
        for settings in NSApp.windows where settings.identifier?.rawValue.contains("Settings") == true { settings.close() }
        SettingsCheckPane.shared.pane = nil
    }

    // MARK: The import

    static func pageShown(spotify: String, missing: Bool) {
        note("import page: spotify key \(spotify), missing music row \(missing)")
    }

    static func resultShown(kinds: [String], flow: Binding<ImportFlowItem?>) {
        note("import result: \(kinds.joined(separator: ", "))")
        self.flow = flow
    }

    private static func importPages(_ window: Window) async {
        window.navigation.open(.importAppleMusic)
        try? await Task.sleep(for: .seconds(2))
        note("apple music: permission \(String(describing: MusicAuthorization.currentStatus)) (not asked)")
        let sample = ImportSamples.library(from: window.library)
        window.navigation.open(.importResult(sample))
        try? await Task.sleep(for: .seconds(2))
        // Continue: the shared flow in a sheet over the window.
        flow?.wrappedValue = ImportFlowItem(library: sample)
        try? await Task.sleep(for: .seconds(2))
        let main = NSApp.windows.first { $0.identifier?.rawValue == MainWindowScene.id }
        note("import flow: sheet shown \(main?.attachedSheet != nil), size \(main?.attachedSheet.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-")")
        flow?.wrappedValue = nil
        try? await Task.sleep(for: .seconds(1))
        // The flow's matching on its own, against the server (reads only; nothing is written).
        guard let client = window.account.client else { note("no client"); return }
        let model = ImportFlowModel(library: sample)
        model.startMatching(client: client, library: window.library)
        for _ in 0..<120 where model.step == .matching { try? await Task.sleep(for: .milliseconds(500)) }
        note("import flow matched: step \(model.step), songs \(model.songTotals.found) of \(model.songTotals.total) found, parts \(model.parts.count)")
        window.navigation.select(.home)
        try? await Task.sleep(for: .seconds(1))
    }

    // MARK: The recap

    private static func recap(_ window: Window) async {
        let wasPlaying = window.player.isPlaying
        window.openWindow(id: RecapWindow.id)
        try? await Task.sleep(for: .seconds(8))
        let recapWindow = NSApp.windows.first { $0.identifier?.rawValue.contains(RecapWindow.id) == true && $0.isVisible }
        note("recap window: shown \(recapWindow != nil), \(recapWindow.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "-"), playing before \(wasPlaying), after \(window.player.isPlaying)")
        // Esc closes it (its hidden Close button).
        if let recapWindow {
            recapWindow.makeKeyAndOrderFront(nil)
            post(key: 53, to: recapWindow)
            try? await Task.sleep(for: .seconds(1))
            note("recap window after Esc: visible \(recapWindow.isVisible)")
        }
    }

    private static func post(key: UInt16, to window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: key
            ) { NSApp.postEvent(event, atStart: false) }
        }
    }
}
#endif
