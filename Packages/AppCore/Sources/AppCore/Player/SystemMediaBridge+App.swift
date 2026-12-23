import Foundation
import PlaybackKit
import SubsonicKit

extension SystemMediaBridge {
    /// The bridge for the app, with lock-screen covers from the shared image cache.
    public static func forApp(player: PlayerModel, account: AccountModel) -> SystemMediaBridge {
        let bridge = SystemMediaBridge(player: player) { song in
            // Flutter's size for the lock screen; a downloaded cover first.
            let local = OfflineCovers.shared.file(for: song.coverArt)
            guard let url = local ?? account.client?.coverArtURL(song.coverArt ?? song.id, size: 800) else { return nil }
            return await ArtworkCache.shared.image(url: url, maxPixel: 800)
        }
        // The cover came after the server's stand-in for it (N110).
        Task { [weak bridge, weak player] in
            for await id in NotificationCenter.default.notifications(named: CoverArrivals.notification).map({ $0.object as? String }) {
                guard let bridge, let player else { return }
                if let song = player.currentSong, id == song.coverArt ?? song.id { bridge.reloadArtwork() }
            }
        }
        return bridge
    }
}
