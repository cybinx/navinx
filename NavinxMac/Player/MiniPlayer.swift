import AppCore
import AppKit
import PlaybackKit
import SharedKit
import SubsonicKit
import SwiftUI

/// The mini player's window (M5, D311's first-version extra, D321): Window › Mini Player and the bar's button.
/// Closing it leaves the music playing; the main window can close while it stays.
enum MiniPlayerWindow {
    /// SwiftUI keeps the window's frame under its own name for this id, so it opens where it was left.
    static let id = "mini-player"
    static let onTopKey = "mini_player_on_top"
    static let expansionKey = "mini_player_expansion"
}

/// Apple Music's mini player: the cover, with the song, the transport, the scrubber and the volume over it while
/// the pointer is on it (always with VoiceOver on); under it, the lyrics or the queue when asked; "Keep on Top".
struct MiniPlayerView: View {
    static let width: CGFloat = 300

    @Environment(PlayerModel.self) private var player
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage(MiniPlayerWindow.onTopKey) private var staysOnTop = false
    /// "lyrics", "queue" or "" (none).
    @AppStorage(MiniPlayerWindow.expansionKey) private var expansion = ""
    @State private var isHovered = false
    @State private var window: NSWindow?
    @State private var wash = WashFeed()

    var body: some View {
        VStack(spacing: 0) {
            cover
            if !expansion.isEmpty, player.currentSong != nil {
                Divider()
                Group {
                    if expansion == "lyrics" {
                        LyricsReader(fontSize: 16)
                    } else {
                        QueueList(hasSongMenu: false)
                    }
                }
                .frame(height: 320)
            }
        }
        .frame(width: Self.width)
        // The playing song's blurred cover behind it, the main window's and the full player's (M11, D341; M12,
        // D343); the lyrics and queue under the cover lose their own backgrounds over it.
        .environment(\.windowWashShown, player.currentSong != nil)
        .scrollContentBackground(player.currentSong != nil ? .hidden : .automatic)
        .background { WindowWash(isShown: player.currentSong != nil, plain: Color(nsColor: .windowBackgroundColor), feed: wash) }
        // Dark-styled over the cover, as the main window (M12, D344).
        .windowDarkStyle(player.currentSong != nil)
        .background { WindowReader { found($0) } }
        .onChange(of: staysOnTop) { applyLevel() }
        // A link from here (the artist, the album) opens the main window there (`AppNavigator`, as any link).
        .environment(\.openLibraryRoute) { route in
            guard let destination = route.destination else { return }
            openWindow(id: MainWindowScene.id)
            navigator.open(destination)
        }
    }

    private func found(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.isMovableByWindowBackground = true
        // Space plays and pauses here as in the main window (one watch for both, M7).
        SpaceBarPlayback.shared.take(window)
        window.title = "Mini Player"
        applyLevel()
        pageNote("mini player window open, level \(window.level == .floating ? "floating" : "normal")")
    }

    /// "Keep on Top": over other apps' windows (Apple Music's mini player option).
    private func applyLevel() {
        window?.level = staysOnTop ? .floating : .normal
    }

    // MARK: The cover and its controls

    private var cover: some View {
        ZStack {
            if let song = player.currentSong {
                AlbumArtwork(coverArt: song.coverArt, size: Self.width, cornerRadius: 0)
            } else {
                Color(hex: 0x303030).overlay {
                    VStack(spacing: 10) {
                        Image("Logo")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(height: 48)
                        Text("Not Playing")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.54))
                }
            }
            if player.currentSong != nil {
                controls
                    .opacity(isHovered || voiceOver ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: isHovered)
            }
        }
        .frame(width: Self.width, height: Self.width)
        .clipped()
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .environment(\.colorScheme, .dark)
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.25), .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 10) {
                // The window's own buttons stand at the top left.
                HStack(spacing: 4) {
                    Spacer()
                    expansionToggle("Lyrics", systemImage: "quote.bubble", value: "lyrics")
                    expansionToggle("Queue", systemImage: "list.bullet", value: "queue")
                    Button("Keep on Top", systemImage: staysOnTop ? "pin.fill" : "pin") { staysOnTop.toggle() }
                        .foregroundStyle(staysOnTop ? Palette.accent : .white.opacity(0.8))
                        .accessibilityValue(staysOnTop ? "On" : "Off")
                        .help("Keep on Top")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.system(size: 13))
                Spacer(minLength: 0)
                transport
                Spacer(minLength: 0)
                songLines
                PlaybackProgress()
                VolumeBar()
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
    }

    private func expansionToggle(_ label: String, systemImage: String, value: String) -> some View {
        let isOn = expansion == value
        return Button(label, systemImage: systemImage) { expansion = isOn ? "" : value }
            .foregroundStyle(isOn ? Palette.accent : .white.opacity(0.8))
            .accessibilityValue(isOn ? "Open" : "Closed")
            .help(label)
    }

    private var transport: some View {
        HStack(spacing: 18) {
            GlassCircleButton(label: "Previous", systemImage: "backward.fill", size: 44, iconSize: 18, persistent: false) {
                player.skipPrevious()
            }
            GlassCircleButton(
                label: player.isPlaying ? "Pause" : "Play",
                systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                size: 56,
                iconSize: 26,
                persistent: false
            ) {
                player.playOrPause()
            }
            GlassCircleButton(label: "Next", systemImage: "forward.fill", size: 44, iconSize: 18, persistent: false) {
                player.skipNext()
            }
        }
    }

    @ViewBuilder private var songLines: some View {
        if let song = player.currentSong {
            VStack(spacing: 2) {
                Text(song.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                NowPlayingArtistMenu(song: song, font: .system(size: 12), color: .white.opacity(0.75))
            }
            .frame(maxWidth: .infinity)
        }
    }
}

extension LibraryRoute {
    /// The pages a link can open in the main window (`AppDestination`).
    var destination: AppDestination? {
        switch self {
        case .album(let album): .album(id: album.id)
        case .artist(let artist): .artist(id: artist.id)
        case .playlist(let playlist): .playlist(id: playlist.id)
        case .favorites: .favorites
        case .downloads: .downloads
        default: nil
        }
    }
}
