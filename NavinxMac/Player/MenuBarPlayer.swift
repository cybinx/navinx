import AppCore
import AppKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The menu bar item's window (M7, D326; the owner's first-version extra, D311): the playing song with its cover,
/// the heart, the transport with shuffle and repeat, the scrubber and the volume (the mini player's pieces), and
/// the ways to the main window and the mini player. Shown or hidden in Settings › Appearance.
struct MenuBarPlayer: View {
    /// Settings › Appearance's switch (on by default).
    static let shownKey = "mac_menu_bar_item"
    static let width: CGFloat = 300

    /// The app's mark, the menu bar's size, drawn as the bar draws its icons.
    static let icon: NSImage = {
        let source = NSImage(named: "Logo") ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: nil) ?? NSImage()
        // The logo is tall and narrow (316 × 759): fitted into the menu bar's 16 pt height at its own aspect
        // ratio, centred in a square (M9: drawn into 18 × 18 it was squashed).
        let side: CGFloat = 18
        let glyphHeight: CGFloat = 16
        let aspect = source.size.height > 0 ? source.size.width / source.size.height : 1
        let glyph = NSSize(width: min(glyphHeight * aspect, side), height: glyphHeight)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            source.draw(in: NSRect(
                x: (rect.width - glyph.width) / 2, y: (rect.height - glyph.height) / 2,
                width: glyph.width, height: glyph.height
            ))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Navinx"
        return image
    }()

    @Environment(PlayerModel.self) private var player
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 12) {
            if let song = player.currentSong.map(player.latest) {
                songRow(song)
                transport
                PlaybackProgress()
                VolumeBar()
            } else {
                notPlaying
            }
            Divider().overlay(.white.opacity(0.15))
            HStack {
                Button("Open Navinx") { MainWindowOpener.shared.open() }
                Spacer()
                Button("Mini Player", systemImage: "pip.enter") {
                    NSApp.activate()
                    openWindow(id: MiniPlayerWindow.id)
                }
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.8))
        }
        .padding(14)
        .frame(width: Self.width)
        .background(Color(hex: 0x1E1E1E))
        .environment(\.colorScheme, .dark)
        // A link from here (the artist) opens the main window there, as any link.
        .environment(\.openLibraryRoute) { route in
            guard let destination = route.destination else { return }
            navigator.open(destination)
            MainWindowOpener.shared.open()
        }
        .onAppear { pageNote("menu bar item shown, song=\(player.currentSong != nil)") }
    }

    private func songRow(_ song: Song) -> some View {
        HStack(spacing: 10) {
            AlbumArtwork(coverArt: song.coverArt, size: 56, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                NowPlayingArtistMenu(song: song, font: .system(size: 12), color: .white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(
                song.starred ? "Remove from favorites" : "Add to favorites",
                systemImage: song.starred ? "heart.fill" : "heart"
            ) {
                Task { await player.toggleFavorite() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.system(size: 15))
            .foregroundStyle(song.starred ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.white.opacity(0.7)))
            .help(song.starred ? "Remove from favorites" : "Add to favorites")
        }
    }

    private var transport: some View {
        HStack(spacing: 22) {
            modeToggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) { player.toggleShuffle() }
            Button("Previous", systemImage: "backward.fill") { player.skipPrevious() }
                .font(.system(size: 17))
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                player.playOrPause()
            }
            .font(.system(size: 26))
            .frame(width: 32)
            Button("Next", systemImage: "forward.fill") { player.skipNext() }
                .font(.system(size: 17))
            modeToggle(
                "Repeat",
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: player.repeatMode != .off
            ) { player.toggleRepeat() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
    }

    private func modeToggle(_ label: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.white.opacity(0.6)))
            .accessibilityValue(isOn ? "On" : "Off")
            .help(label)
    }

    private var notPlaying: some View {
        VStack(spacing: 8) {
            Image("Logo")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(height: 40)
            Text("Not Playing")
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.54))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
