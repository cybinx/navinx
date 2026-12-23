import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The iPhone's now playing as the Mac's full player (M5, D321): over the whole window from the bar's cover, always
/// dark; the iPhone's page beside the lyrics or the queue (its pages, as Apple Music's full player has the lyrics
/// beside the cover). Esc or the chevron closes it. **Its background is the window's (M12, D343):** the same
/// blurred cover from the same feed (`WashLayers`), filling the same frame, so as it opens nothing behind changes;
/// only the cover, the controls, the lyrics and the level bars arrive. Everything the iPhone's now
/// playing has: the cover (smaller while paused), the current line's capsule, title and artist (a menu: Go to
/// Artist, Go to Album), the heart and Add to, the stars (with the setting), the scrubber, the transport with
/// shuffle and repeat, the volume, AirPlay, Lyrics, Queue, Translate, and ⋯ (sleep timer, speed, Song Info).
struct FullPlayer: View {
    @Environment(PlayerPanes.self) private var panes
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    @AppStorage(LyricsSettings.showsCurrentLineCapsule) private var showsLyricPill = false
    @AppStorage(PlayerDisplayOptions.showsRatingStars) private var showsStarRatings = false

    /// The window's blurred cover: this page's background too, and what the level bars let through.
    @Environment(WashFeed.self) private var wash
    @State private var cover: NSImage?
    @State private var coverFailed = false

    private struct CoverKey: Hashable {
        var coverArt: String?
        var isOnline: Bool
        /// The cover came after the server's stand-in for it (N110).
        var arrivals: Int
    }

    private var cachedCover: NSImage? {
        NowPlayingCovers.cached(for: player.currentSong?.coverArt, client: account.client)
    }

    var body: some View {
        ZStack(alignment: .top) {
            // The window's own background again, over its pages (it takes the clicks too), with the song's level bars
            // between the blurred cover and the scrim: muted with the cover, part of the picture (M12 part 2, D349).
            WashLayers(feed: wash, takesClicks: true) {
                if showsContent { BackdropLevels(picture: wash.picture) }
            }
            if showsContent {
                content
                topBar
            }
        }
        .environment(\.colorScheme, .dark)
        // Going to a page closes the player first, as every page opened from the iPhone's does.
        .environment(\.openLibraryRoute) { route in
            panes.showsFullPlayer = false
            openRoute(route)
        }
        .showsLyrics(nil)
        .task(id: CoverKey(
            coverArt: player.currentSong?.coverArt,
            isOnline: account.client != nil,
            arrivals: CoverArrivals.shared.count(player.currentSong?.coverArt)
        )) { await loadCover() }
        .onChange(of: player.currentSong == nil) { _, isEmpty in
            if isEmpty { close() }
        }
        .background {
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .hidden()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing")
    }

    private func close() {
        withAnimation(.snappy) { panes.showsFullPlayer = false }
    }

    /// Always, but for the check's sample of the background alone.
    private var showsContent: Bool {
        #if DEBUG
        if WashCheck.hidesPlayerContent { return false }
        #endif
        return true
    }

    // MARK: Layout

    private var content: some View {
        GeometryReader { proxy in
            let aside = panes.fullAside
            let column = min(aside == nil ? 520 : 440, max(proxy.size.width * (aside == nil ? 0.6 : 0.42), 300))
            HStack(spacing: 40) {
                playerColumn
                    .frame(width: column)
                if let aside {
                    Group {
                        switch aside {
                        case .lyrics: LyricsReader(ink: .white, fontSize: 26)
                        case .queue: QueueList()
                        }
                    }
                    .frame(maxWidth: 640, maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 40)
            .padding(.top, 60)
            .padding(.bottom, 28)
            .animation(.easeInOut(duration: 0.3), value: panes.fullAside)
        }
    }

    private var playerColumn: some View {
        VStack(spacing: 14) {
            artwork
                .frame(maxHeight: .infinity)
            if showsLyricPill {
                CurrentLineCapsule { panes.fullAside = .lyrics }
            }
            titleRow
            if showsStarRatings, player.currentSong != nil {
                RatingStars()
            }
            PlaybackProgress()
            controls
            VolumeBar()
            bottomActions
        }
    }

    /// The chevron closes; Translate (with the lyrics beside) and ⋯ on the right, as the iPhone's top bar.
    private var topBar: some View {
        HStack(spacing: 12) {
            GlassCircleButton(label: "Close", systemImage: "chevron.down", size: 34, iconSize: 14) { close() }
                .help("Close (Esc)")
            Spacer()
            if panes.fullAside == .lyrics {
                TranslateButton(ink: .white)
                    .font(.system(size: 15))
            }
            GlassMenuButton(label: "More", systemImage: "ellipsis", size: 34, iconSize: 15) {
                NowPlayingMoreItems()
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
    }

    // MARK: Pieces

    /// Flutter `_buildArtwork`: smaller while paused, springing back on playing.
    private var artwork: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { coverImage }
            .clipShape(.rect(cornerRadius: 16))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 10)
            .scaleEffect(player.isPlaying ? 1 : 0.86)
            .animation(.timingCurve(0.34, 1.25, 0.64, 1, duration: 0.48), value: player.isPlaying)
            .accessibilityElement()
            .accessibilityLabel("Cover")
    }

    @ViewBuilder
    private var coverImage: some View {
        if let cover = cachedCover ?? cover {
            Image(nsImage: cover).resizable().scaledToFill()
        } else if player.currentSong?.coverArt == nil {
            Color(hex: 0x303030).overlay {
                Image("Logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 64)
                    .foregroundStyle(.white.opacity(0.54))
            }
        } else if coverFailed {
            Color(hex: 0x303030).overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.54))
            }
        }
    }

    private var titleRow: some View {
        let song = player.currentSong
        let isStarred = song?.starred ?? false
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                ScrollingLabel(text: song?.title ?? "", font: .system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                NowPlayingArtistMenu(song: song, font: .system(size: 16), color: .white.opacity(0.75))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GlassCircleButton(
                label: isStarred ? "Remove from favorites" : "Add to favorites",
                systemImage: isStarred ? "heart.fill" : "heart",
                size: 34,
                iconSize: 14,
                color: isStarred ? Palette.accent : .white
            ) {
                Task { await player.toggleFavorite() }
            }
            GlassMenuButton(label: "Add to", systemImage: "plus", size: 34, iconSize: 14) {
                if let song { AddToItems(song: song) }
            }
        }
    }

    /// Flutter `PlaybackControls`: shuffle and repeat at the ends, Next never disabled (D25).
    private var controls: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            modeToggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) { player.toggleShuffle() }
            Spacer(minLength: 0)
            GlassCircleButton(label: "Previous", systemImage: "backward.fill", size: 54, iconSize: 22, persistent: false) {
                player.skipPrevious()
            }
            Spacer(minLength: 0)
            GlassCircleButton(
                label: player.isPlaying ? "Pause" : "Play",
                systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                size: 66,
                iconSize: 32,
                persistent: false
            ) {
                player.playOrPause()
            }
            Spacer(minLength: 0)
            GlassCircleButton(label: "Next", systemImage: "forward.fill", size: 54, iconSize: 22, persistent: false) {
                player.skipNext()
            }
            Spacer(minLength: 0)
            modeToggle(
                "Repeat",
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: player.repeatMode != .off
            ) { player.toggleRepeat() }
            Spacer(minLength: 0)
        }
    }

    private func modeToggle(_ label: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        GlassCircleButton(
            label: label,
            systemImage: systemImage,
            size: 36,
            iconSize: 15,
            color: isOn ? Palette.accent : .white.opacity(0.6),
            persistent: isOn,
            action: action
        )
        .accessibilityValue(isOn ? "On" : "Off")
    }

    /// Flutter `NowPlayingBottomActions`: AirPlay, Lyrics and Queue.
    private var bottomActions: some View {
        let idle = Color.white.opacity(0.7)
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            SoundOutputButton(side: 34, iconSize: 16, color: idle)
            Spacer(minLength: 0)
            GlassCircleButton(label: "Lyrics", systemImage: "quote.bubble", size: 38, iconSize: 16, color: idle, persistent: panes.fullAside == .lyrics) {
                panes.toggleFull(.lyrics)
            }
            .accessibilityValue(panes.fullAside == .lyrics ? "Open" : "Closed")
            Spacer(minLength: 0)
            GlassCircleButton(label: "Queue", systemImage: "list.bullet", size: 38, iconSize: 16, color: idle, persistent: panes.fullAside == .queue) {
                panes.toggleFull(.queue)
            }
            .accessibilityValue(panes.fullAside == .queue ? "Open" : "Closed")
            Spacer(minLength: 0)
        }
    }

    // MARK: The cover

    private func loadCover() async {
        guard let url = NowPlayingCovers.url(for: player.currentSong?.coverArt, client: account.client) else {
            cover = nil
            coverFailed = player.currentSong?.coverArt != nil
            return
        }
        let image = await ArtworkCache.shared.image(url: url, maxPixel: NowPlayingCovers.coverPixels)
        guard !Task.isCancelled else { return }
        cover = image
        coverFailed = image == nil
    }
}

/// Now playing's artist name (the iPhone's `NowPlayingArtistMenu`, C84): a click opens a small menu, "Go to
/// Artist" (or each of several artists by name) and "Go to Album".
struct NowPlayingArtistMenu: View {
    let song: Song?
    let font: Font
    let color: Color

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        let artists = song?.displayArtists ?? []
        Menu {
            if artists.count > 1 {
                Section { ArtistChoiceItems(artists: artists) }
            } else {
                Button("Go to Artist", systemImage: "person") {
                    if let artist = artists.first {
                        ArtistOpening.open(artist, client: account.client, toasts: toasts, route: openRoute)
                    }
                }
                .disabled(artists.isEmpty)
            }
            Button("Go to Album", systemImage: "opticaldisc") {
                guard let song, let albumID = song.albumID else { return }
                openRoute(.album(Album(id: albumID, name: song.album ?? "")))
            }
            .disabled(song?.albumID == nil)
        } label: {
            Text(artists.isEmpty ? "Unknown Artist" : artists.map(\.name).joined(separator: ", "))
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .menuOrder(.fixed)
        .fixedSize(horizontal: false, vertical: true)
    }
}
