#if DEBUG
import AppCore
import Foundation
import PlaybackKit
import SharedKit

/// M8's one check of the embedded widgets (debug builds only, with `-WidgetCheck`): the extension inside the app,
/// and the App Group's snapshot the app writes for it after the launch's sign-in and library load, plus the playing
/// song's line written at once (`flush`, nothing played). Counts and states only, never a name, an id or a path.
@MainActor
enum WidgetCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-WidgetCheck") }

    private static var hasRun = false

    static func note(_ line: String) {
        print("WidgetCheck \(line)")
        fflush(stdout)
    }

    static func runIfAsked(account: AccountModel, library: LibraryModel, player: PlayerModel) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        let plugIns = Bundle.main.builtInPlugInsURL
        let appex = plugIns?.appending(path: "NavinxWidgets.appex")
        let extensionBundle = appex.flatMap { Bundle(url: $0) }
        note("extension inside the app: \(extensionBundle != nil)")
        note("extension's point: \(extensionPoint(extensionBundle) ?? "none")")
        note("extension's version matches the app's: \(versions(extensionBundle) == versions(Bundle.main))")
        guard let store = WidgetStore.shared else {
            note("App Group container: none")
            exit(1)
        }
        note("App Group container: present")
        while account.state != .authenticated { try? await Task.sleep(for: .milliseconds(300)) }
        await library.loadLibraryIfNeeded()
        try? await Task.sleep(for: .seconds(4))
        await WidgetSnapshotWriter.shared?.flush()
        guard let snapshot = store.read() else {
            note("snapshot: none")
            exit(1)
        }
        note("snapshot: signedIn \(snapshot.signedIn), song \(snapshot.nowPlaying != nil) "
            + "(playing \(snapshot.nowPlaying?.isPlaying ?? false), cover \(snapshot.nowPlaying?.cover != nil)), "
            + "player has a song \(player.currentSong != nil)")
        note("snapshot: recent albums \(snapshot.latestAlbums.count) (with covers "
            + "\(snapshot.latestAlbums.filter { $0.cover != nil }.count)), playlists \(snapshot.playlists.count), "
            + "reloading \(snapshot.playlistsReloading)")
        let covers = snapshot.coverNames.filter(store.hasCover).count
        note("cover files on disk for the snapshot: \(covers) of \(snapshot.coverNames.count)")
        note("done")
        exit(0)
    }

    private static func extensionPoint(_ bundle: Bundle?) -> String? {
        (bundle?.infoDictionary?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
    }

    private static func versions(_ bundle: Bundle?) -> [String] {
        ["CFBundleShortVersionString", "CFBundleVersion"].map { bundle?.infoDictionary?[$0] as? String ?? "" }
    }
}
#endif
