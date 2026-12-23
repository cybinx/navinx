import AppCore
import DeviceIdentity
import ImageIO
import SubsonicKit
import SwiftUI
import UIKit

/// Flutter `AlbumArtwork`: a cover by Subsonic ID or full URL, with its gradient and note
/// placeholder while loading or on failure, and the default soft shadow above 60 pt. A downloaded
/// cover comes from its file first, so it shows offline too (Flutter's `art_<coverArt>.jpg`).
struct AlbumArtwork: View {
    let coverArt: String?
    let size: CGFloat
    var cornerRadius: CGFloat = 6
    /// Fills the space it's given (the grid) instead of a fixed `size` frame.
    var flexible = false
    /// The album and playlist pages' larger header shadow.
    var prominentShadow = false

    @Environment(AccountModel.self) private var account
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    /// `arrivals`: the same cover again, once it came after the server's stand-in (N110).
    private struct Load: Hashable {
        var url: URL?
        var arrivals: Int
    }

    /// With the URL it's for: a view whose cover changes in place shows nothing of the last one.
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let pixels = ArtworkCache.pixels(size: size, scale: displayScale)
        let client = account.client
        // Offline, a cover not downloaded may still be in the cache from when the app was online.
        let url = OfflineCovers.shared.file(for: coverArt) ?? client?.coverArtURL(coverArt, size: pixels.request)
            ?? ArtworkCache.shared.offlineURL(coverArt, size: pixels.request, profileID: account.active?.id.uuidString)
        let image = (loaded?.url == url ? loaded?.image : nil) ?? url.flatMap { ArtworkCache.shared.cached(url: $0, maxPixel: pixels.decode) }
        let isDark = colorScheme == .dark

        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .frame(width: flexible ? nil : size, height: flexible ? nil : size)
            .shadow(
                color: .black.opacity(prominentShadow ? (isDark ? 0.35 : 0.2) : (size > 60 ? (isDark ? 0.22 : 0.14) : 0)),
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
                // An earlier cover's load that ends late doesn't put it back.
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
                .font(.system(size: min(max(size / 3, 16), 60)))
                .foregroundStyle(colorScheme == .dark ? .white.opacity(0.24) : .black.opacity(0.12))
        }
    }
}

/// Flutter `PlaylistArtwork`: the playlist's cover, else a mosaic of its songs' covers, else the
/// red tile. Flutter also saves mosaics (`PlaylistCoverService`) for a playlist with songs and no cover,
/// which isn't here: Navidrome leaves one without a cover only for a moment (measured in C9, once in
/// 40 renames, back within 2 seconds). An empty playlist often has none after a rename: the red tile.
struct PlaylistArtwork: View {
    let playlist: Playlist
    let size: CGFloat
    var cornerRadius: CGFloat = 6
    var flexible = false
    var prominentShadow = false

    var body: some View {
        if let cover = playlist.coverArt, !cover.isEmpty {
            AlbumArtwork(coverArt: cover, size: size, cornerRadius: cornerRadius, flexible: flexible, prominentShadow: prominentShadow)
        } else {
            let covers = Self.mosaic(playlist.songs ?? [])
            switch covers.count {
            case 4:
                mosaic(covers)
            case 1:
                AlbumArtwork(coverArt: covers[0], size: size, cornerRadius: cornerRadius, flexible: flexible, prominentShadow: prominentShadow)
            default:
                placeholderTile
            }
        }
    }

    /// Flutter's four mosaic slots from the distinct covers (fewer than four repeat), or the only one.
    nonisolated static func mosaic(_ songs: [Song]) -> [String] {
        var seen = Set<String>()
        var covers: [String] = []
        for song in songs {
            let cover = song.coverArt ?? song.id
            if !cover.isEmpty, seen.insert(cover).inserted { covers.append(cover) }
        }
        switch covers.count {
        case 0, 1: return covers
        case 2: return [covers[0], covers[1], covers[1], covers[0]]
        case 3: return [covers[0], covers[1], covers[2], covers[0]]
        default: return Array(covers.prefix(4))
        }
    }

    private func mosaic(_ covers: [String]) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(0..<2, id: \.self) { column in
                        AlbumArtwork(coverArt: covers[row * 2 + column], size: size / 2, cornerRadius: 0, flexible: true)
                    }
                }
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius))
        .frame(width: flexible ? nil : size, height: flexible ? nil : size)
    }

    /// In the chosen accent, as the Library's other playlist tiles (Flutter's fixed red; D193).
    private var placeholderTile: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(Palette.accent.opacity(0.15))
            .overlay {
                Image(systemName: "music.note.list")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(Palette.accent)
            }
            .frame(width: flexible ? nil : size, height: flexible ? nil : size)
    }
}
