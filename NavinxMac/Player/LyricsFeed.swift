import AppCore
import Foundation
import IOKit.pwr_mgt
import Lyrics
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The playing song's lyrics for every view that shows them (the pane, the full player, the mini player), loaded
/// once a song as the iPhone's now playing loads them (`_fetchLyrics`, C10, D179): a downloaded song's saved lyrics
/// first; offline nothing else; back online a song with none asks again. One for the app (M5).
@Observable
final class LyricsFeed {
    /// What the lines were loaded for: the song, whether online, and the reloads after a yes to the question.
    struct Key: Hashable {
        var id: String?
        var isOnline: Bool
        var reload: Int
    }

    /// The current song's lines; nil while loading, empty when it has none.
    private(set) var lines: [LyricLine]?
    /// The song `lines` are for.
    private(set) var songID: String?
    /// What the finished load was for, so the lookup question waits for the current song's own answer.
    private(set) var loadedFor: Key?
    /// Bumped to load the current song's lyrics again (D179's yes).
    var reloads = 0
    /// D179's question is shown at most once a run of the app, however many views show lyrics.
    var hasAskedLookup = false

    /// The views showing lyrics now, oldest first; the first hosts the translation's download (C38).
    private(set) var viewers: [UUID] = []
    private var loadingKey: Key?
    private var loading: Task<Void, Never>?
    private var wake: IOPMAssertionID?

    /// Loads for `song` unless it's what's loaded or loading already.
    func follow(song: Song?, client: SubsonicClient?, downloads: DownloadModel) {
        let key = Key(id: song?.id, isOnline: client != nil, reload: reloads)
        guard key != loadingKey else { return }
        loadingKey = key
        loading?.cancel()
        guard let song else {
            show([], for: nil, key: nil)
            return
        }
        // Back online, a song whose lyrics were found keeps them; only one with none asks again.
        if songID == song.id, lines?.isEmpty == false {
            loadedFor = key
            return
        }
        show(nil, for: song.id, key: nil)
        let saved = downloads.savedLyrics(songID: song.id)
        loading = Task { [weak self] in
            let loader = LyricsLoader(client: client, lrclib: .shared, usesLRCLib: { LyricsSettings.usesLRCLib }, saved: { _ in saved })
            let lines = await loader.lines(songID: song.id, artist: song.artist, title: song.title)
            guard !Task.isCancelled else { return }
            self?.show(lines, for: song.id, key: key)
        }
    }

    private func show(_ lines: [LyricLine]?, for songID: String?, key: Key?) {
        self.lines = lines
        self.songID = songID
        loadedFor = key
        // Each new lyric is checked for a translation, and translated if the button was left on (C38).
        LyricsTranslationModel.shared.show(songID: songID, lines: lines)
    }

    // MARK: The viewers and the screen

    func arrive(_ viewer: UUID) {
        if !viewers.contains(viewer) { viewers.append(viewer) }
    }

    func leave(_ viewer: UUID) {
        viewers.removeAll { $0 == viewer }
    }

    /// Settings' "Keep Screen On" (Flutter `_syncLyricsWakelock`): on a Mac a power assertion keeps the display
    /// awake while lyrics are showing and music plays (the plan's "Not on the Mac": `IOPMAssertion`).
    func syncWake(isPlaying: Bool, keepsScreenOn: Bool) {
        let wanted = !viewers.isEmpty && isPlaying && keepsScreenOn
        if wanted, wake == nil {
            var id = IOPMAssertionID(0)
            let made = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Showing lyrics" as CFString,
                &id
            )
            if made == kIOReturnSuccess { wake = id }
        } else if !wanted, let id = wake {
            IOPMAssertionRelease(id)
            wake = nil
        }
        pageNote("lyrics wake \(wake != nil ? "held" : "released") viewers=\(viewers.count)")
    }

    var holdsWake: Bool { wake != nil }
}

extension View {
    /// A view that shows the playing song's lyrics: the feed follows the song while it's up, and with a `viewer` it
    /// counts as one showing them (the screen's wake, the translation's download). Without, it only keeps the lines
    /// loaded (the full player's current-line capsule, as the iPhone's now playing loads them on every page).
    func showsLyrics(_ viewer: UUID?) -> some View {
        modifier(ShowsLyrics(viewer: viewer))
    }
}

private struct ShowsLyrics: ViewModifier {
    let viewer: UUID?

    @Environment(LyricsFeed.self) private var feed
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(ToastCenter.self) private var toasts
    @AppStorage(LyricsSettings.holdsScreenAwake) private var keepsScreenOn = true

    private var key: LyricsFeed.Key {
        LyricsFeed.Key(id: player.currentSong?.id, isOnline: account.client != nil, reload: feed.reloads)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: key, initial: true) {
                feed.follow(song: player.currentSong, client: account.client, downloads: downloads)
            }
            .onAppear {
                guard let viewer else { return }
                feed.arrive(viewer)
                feed.syncWake(isPlaying: player.isPlaying, keepsScreenOn: keepsScreenOn)
                LyricsTranslationModel.shared.onFailure = { [toasts] in
                    toasts.show("Translation isn't available for these lyrics")
                }
            }
            .onDisappear {
                guard let viewer else { return }
                feed.leave(viewer)
                feed.syncWake(isPlaying: player.isPlaying, keepsScreenOn: keepsScreenOn)
            }
            .onChange(of: player.isPlaying) { feed.syncWake(isPlaying: player.isPlaying, keepsScreenOn: keepsScreenOn) }
            .onChange(of: keepsScreenOn) { feed.syncWake(isPlaying: player.isPlaying, keepsScreenOn: keepsScreenOn) }
    }
}
