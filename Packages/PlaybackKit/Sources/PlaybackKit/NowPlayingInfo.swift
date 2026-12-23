@preconcurrency import MediaPlayer
import SubsonicKit

/// The lock screen's (iPhone) and Control Center's (both) text and timing; `SystemMediaBridge` on each
/// platform publishes it.
enum NowPlayingInfo {
    /// `speed` is the rate the lock screen's clock runs at while playing; the default rate stays 1.
    static func make(
        song: Song, duration: TimeInterval, position: TimeInterval, isPlaying: Bool, speed: Double = 1
    ) -> [String: Any] {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : TimeInterval(song.duration ?? 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if let artist = song.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = song.album { info[MPMediaItemPropertyAlbumTitle] = album }
        return info
    }
}
