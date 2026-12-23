import Foundation
import Lyrics

/// Flutter's lyrics settings (`PlayerUiSettingsService`, `StorageService`), with its keys and
/// defaults. Their switches are C11's; until then they stay at the defaults.
public nonisolated enum LyricsSettings: Sendable {
    public static let softensOtherLines = "lyrics_blur_unfocused"
    public static let alignment = "lyrics_alignment"
    public static let glowsCurrentLine = "lyrics_glow_effect"
    public static let holdsScreenAwake = "lyrics_keep_screen_on"
    public static let showsCurrentLineCapsule = "player_show_live_lyric_under_artwork"
    public static let lrclibFallback = "lrclib_fallback"
    /// Now playing's Translate button (C38); not in Flutter.
    public static let translate = "lyrics_translate"

    /// Off until the user says yes (D179, unlike Flutter's on by default): the question on the lyrics
    /// page or the Settings switch. Downloads follow the same answer and never ask.
    public static var usesLRCLib: Bool { usesLRCLib(in: .standard) }

    public static func usesLRCLib(in defaults: UserDefaults) -> Bool {
        LyricsLookupPermission.allows(answer: defaults.object(forKey: lrclibFallback) as? Bool)
    }
}

/// Whether lyrics may be looked up on LRCLIB (D179): asked once, the first time the lyrics page shows a
/// song with none. The answer is `LyricsSettings.lrclibFallback`: absent until asked, then `true` or `false`.
public nonisolated enum LyricsLookupPermission: Sendable {
    public static let title = "Look for lyrics online?"
    public static let message = "Your server has no lyrics for this song. Navinx can look them up on LRCLIB (lrclib.net), a free public lyrics service. Only the artist and song title are sent. You can change this in Settings → Playback."
    public static let allowTitle = "Look Up Lyrics"
    public static let declineTitle = "Not Now"

    /// Never answered is no.
    public static func allows(answer: Bool?) -> Bool { answer ?? false }

    /// The question shows only on the lyrics page, online, never answered, once the current song's
    /// lyrics have loaded (`lines` not nil) and came back empty.
    public static func asks(answer: Bool?, isLyricsPageShowing: Bool, lines: [LyricLine]?, linesAreForCurrentSong: Bool, isOnline: Bool) -> Bool {
        answer == nil && isLyricsPageShowing && isOnline && linesAreForCurrentSong && lines?.isEmpty == true
    }
}
