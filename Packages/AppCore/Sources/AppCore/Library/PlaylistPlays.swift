import Foundation
import SubsonicKit

/// When each playlist was last played from, on this device, for the Library's Recently played sort (D385).
/// Navidrome keeps no such date, so it is kept here, per account (`AccountKey.mark`: the profile, its
/// server and its username), in `UserDefaults`. "Played from" is playback started from the playlist: its
/// Play or Shuffle, a song tapped in it, its play disc or menu, a favourite playlist's row on Home, and
/// the car's, Siri's, the Shortcuts' and the widgets' starts of it.
public nonisolated enum PlaylistPlays {
    /// The most kept per account; the oldest go first (deleted playlists' dates go this way).
    public static let limit = 500

    /// Posted after each play is recorded (the Mac's sidebar follows it, N100's Mac part).
    public static let changed = Notification.Name("PlaylistPlays.changed")

    static func key(account: String) -> String { "playlist_plays_\(account)" }

    /// Each playlist's last play, by ID; none without an account.
    public static func dates(account: String?, defaults: UserDefaults = .standard) -> [String: Date] {
        guard let account, let saved = defaults.dictionary(forKey: key(account: account)) as? [String: Double] else { return [:] }
        return saved.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Playback started from `playlistID` for `account` (nothing without one).
    public static func record(_ playlistID: String, account: String?, at date: Date = .now, defaults: UserDefaults = .standard) {
        guard let account, !playlistID.isEmpty else { return }
        var saved = defaults.dictionary(forKey: key(account: account)) as? [String: Double] ?? [:]
        saved[playlistID] = date.timeIntervalSince1970
        if saved.count > limit {
            for (id, _) in saved.sorted(by: { $0.value < $1.value }).prefix(saved.count - limit) { saved[id] = nil }
        }
        defaults.set(saved, forKey: key(account: account))
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The same, for the account signed in.
    public static func record(_ playlistID: String, profile: ServerProfile?) {
        record(playlistID, account: profile?.accountKey.mark)
    }
}
