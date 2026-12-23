import AppCore
import AppKit
import SubsonicKit
import SwiftUI

/// The iPhone's `AlbumArtwork` (`Navinx/Common/Artwork.swift`) on AppKit: the same cache, addresses and
/// placeholder; the image is an `NSImage`.
struct AlbumArtwork: View {
    let coverArt: String?
    let size: CGFloat
    var cornerRadius: CGFloat = 6
    /// Fills the space it's given (a grid's cell) instead of a fixed `size` frame (the iPhone's).
    var flexible = false
    /// The album and playlist pages' larger header shadow (the iPhone's).
    var prominentShadow = false

    @Environment(AccountModel.self) private var account
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    /// `arrivals`: the same cover again, once it came after the server's stand-in (N110).
    private struct Load: Hashable {
        var url: URL?
        var arrivals: Int
    }

    @State private var loaded: (url: URL, image: NSImage)?

    var body: some View {
        let pixels = ArtworkCache.pixels(size: size, scale: displayScale)
        let client = account.client
        // Offline, a cover not downloaded may still be in the cache from when the app was online.
        let url = OfflineCovers.shared.file(for: coverArt) ?? client?.coverArtURL(coverArt, size: pixels.request)
            ?? ArtworkCache.shared.offlineURL(coverArt, size: pixels.request, profileID: account.active?.id.uuidString)
        let image = (loaded?.url == url ? loaded?.image : nil) ?? url.flatMap { ArtworkCache.shared.cached(url: $0, maxPixel: pixels.decode) }

        Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .frame(width: flexible ? nil : size, height: flexible ? nil : size)
            .shadow(
                color: .black.opacity(prominentShadow ? (colorScheme == .dark ? 0.35 : 0.2) : (size > 60 ? (colorScheme == .dark ? 0.22 : 0.14) : 0)),
                radius: prominentShadow ? 8 : size / 20,
                y: prominentShadow ? 8 : size / 30
            )
            .task(id: Load(url: url, arrivals: CoverArrivals.shared.count(coverArt))) {
                if loaded?.url != url { loaded = nil }
                guard let url else { return }
                if let client, let profileID = account.active?.id.uuidString {
                    ArtworkCache.shared.remember(client, profileID: profileID)
                }
                let image = await ArtworkCache.shared.image(url: url, maxPixel: pixels.decode, cacheOnly: client == nil)
                guard !Task.isCancelled else { return }
                loaded = image.map { (url: url, image: $0) }
            }
    }

    private var placeholder: some View {
        LinearGradient(
            colors: [Color(light: 0xE0E0E0, dark: 0x2A2A2A), Color(light: 0xEEEEEE, dark: 0x1A1A1A)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "music.note")
                .font(.system(size: min(max(size / 3, 12), 60)))
                .foregroundStyle(colorScheme == .dark ? .white.opacity(0.24) : .black.opacity(0.12))
        }
    }
}
