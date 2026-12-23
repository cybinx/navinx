import AppCore
import AppKit
import PlaybackKit
import SharedKit
import SubsonicKit

/// The Dock icon's menu (M7, D326): the playing song and its controls as Apple Music's (Play or Pause, Next,
/// Previous, Like, Shuffle, Repeat), then the iPhone's quick actions (C39, D146), which a Mac has no icon for:
/// Search, Liked Songs, Shuffle Library and Downloaded Songs. Made afresh each time the Dock asks.
@MainActor
enum DockMenu {
    static func make(player: PlayerModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let song = player.currentSong.map(player.latest) {
            menu.addItem(heading(song.title))
            if let artist = song.artist, !artist.isEmpty { menu.addItem(heading(artist)) }
            menu.addItem(.separator())
            menu.addItem(item(player.isPlaying ? "Pause" : "Play") { player.playOrPause() })
            menu.addItem(item("Next") { player.skipNext() })
            menu.addItem(item("Previous") { player.skipPrevious() })
            menu.addItem(item(song.starred ? "Remove from Liked Songs" : "Add to Liked Songs") {
                Task { await player.toggleFavorite() }
            })
            menu.addItem(.separator())
            let shuffle = item("Shuffle") { player.toggleShuffle() }
            shuffle.state = player.isShuffled ? .on : .off
            menu.addItem(shuffle)
            let repeats = NSMenuItem(title: "Repeat", action: nil, keyEquivalent: "")
            let modes = NSMenu()
            for (title, mode) in [("Off", RepeatMode.off), ("All", .all), ("One", .one)] {
                let choice = item(title) { player.changeRepeat(mode) }
                choice.state = player.repeatMode == mode ? .on : .off
                modes.addItem(choice)
            }
            repeats.submenu = modes
            menu.addItem(repeats)
            menu.addItem(.separator())
        }
        // The iPhone's quick actions: the pages open in the main window (it opens if it's closed).
        menu.addItem(item("Search") { run(.search) })
        menu.addItem(item("Liked Songs") { run(.likedSongs) })
        menu.addItem(item("Shuffle Library") { run(.shuffleLibrary) })
        menu.addItem(item("Downloaded Songs") { run(.downloadedSongs) })
        return menu
    }

    /// The titles of what `make` would show, for the check.
    static func titles(player: PlayerModel) -> [String] {
        make(player: player).items.map { $0.isSeparatorItem ? "—" : $0.title }
    }

    private static func heading(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private static func item(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let runner = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = runner
        // The item keeps its runner (a target is held weakly).
        item.representedObject = runner
        return item
    }

    /// The iPhone's four quick actions.
    enum QuickAction {
        case search, likedSongs, shuffleLibrary, downloadedSongs
    }

    /// Runs a quick action as the iPhone's icon does: signed out, the sign-in shows (the main window comes
    /// forward); anything else is said as a toast.
    static func run(_ action: QuickAction) {
        guard let services = IntentServices.shared else { return }
        Task {
            do throws(IntentServices.Answer) {
                switch action {
                case .search: try await services.open(.search(nil))
                case .likedSongs: try await services.open(.favorites)
                case .shuffleLibrary: try await services.play(.library)
                case .downloadedSongs: try await services.open(.downloads)
                }
            } catch {
                if error != .signIn { services.toasts.show(error.message) }
                MainWindowOpener.shared.open()
            }
        }
    }
}

/// A menu item's action as a closure.
final class MenuAction: NSObject {
    private let action: @MainActor () -> Void

    init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    @objc func run() {
        action()
    }
}
