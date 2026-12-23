import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The player bar across the window's bottom on the system's glass (M3; complete in M5, D321), laid out as the
/// Flutter desktop bar (`desktop_player_bar.dart`) and Apple Music's: **the song** (the cover opens the full player,
/// the title goes to its album, the artist to the artist, the level bars while it plays; the heart, Add to, and ⋯
/// with the iPhone's now playing menu; a right-click is the song menu), **the transport** (shuffle, previous,
/// play, next, repeat; the scrubber with the time played and the time left), and **the rest** (Lyrics and Queue
/// open the right-hand pane on that face, AirPlay, the mini player, and the app's own volume, M0's rule).
struct PlayerBar: View {
    static let height: CGFloat = 76

    @Environment(PlayerModel.self) private var player
    @Environment(PlayerPanes.self) private var panes
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 16) {
            song
                .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)
            transport
                .frame(minWidth: 280, maxWidth: 520)
            trailing
                .frame(minWidth: 220, maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height - 16)
        .appGlass(in: .rect(cornerRadius: 18))
        // Songs, an album or a playlist dropped on the bar play next (M7).
        .dropDestination(for: NavinxDrag.self) { drags, _ in
            let dropped = DragBoard.items(for: drags)
            guard !dropped.isEmpty else { return false }
            Task { await SongDrops.playNext(dropped, player: player, account: account, toasts: toasts) }
            return true
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 8)
    }

    // MARK: The song

    @ViewBuilder private var song: some View {
        if let song = player.currentSong {
            let song = player.latest(song)
            HStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { panes.showsFullPlayer = true }
                } label: {
                    AlbumArtwork(coverArt: song.coverArt, size: 44, cornerRadius: 6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Now Playing")
                .help("Open Now Playing")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        AlbumLink(song: song)
                        if player.isPlaying {
                            LevelBars(color: Palette.accent, isPlaying: true)
                                .scaleEffect(0.75, anchor: .leading)
                                .frame(width: 10)
                        }
                    }
                    ArtistNames(artists: song.displayArtists, font: .system(size: 12))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contextMenu { SongMenuItems(song: song) }
                songButtons(song)
            }
        }
    }

    private func songButtons(_ song: Song) -> some View {
        HStack(spacing: 10) {
            Button(
                song.starred ? "Remove from favorites" : "Add to favorites",
                systemImage: song.starred ? "heart.fill" : "heart"
            ) {
                Task { await player.toggleFavorite() }
            }
            .foregroundStyle(song.starred ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
            .help(song.starred ? "Remove from favorites" : "Add to favorites")
            barMenu("Add to", systemImage: "plus") { AddToItems(song: song) }
            barMenu("More", systemImage: "ellipsis") { NowPlayingMoreItems() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 13))
    }

    private func barMenu<Items: View>(_ label: String, systemImage: String, @ViewBuilder items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(label)
        .help(label)
    }

    // MARK: The transport

    private var transport: some View {
        VStack(spacing: 4) {
            HStack(spacing: 20) {
                modeToggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) { player.toggleShuffle() }
                Button("Previous", systemImage: "backward.fill") { player.skipPrevious() }
                    .font(.system(size: 15))
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    player.playOrPause()
                }
                .font(.system(size: 22))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28)
                // Never disabled: on the last song it ends the queue (D25).
                Button("Next", systemImage: "forward.fill") { player.skipNext() }
                    .font(.system(size: 15))
                modeToggle(
                    "Repeat",
                    systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                    isOn: player.repeatMode != .off
                ) { player.toggleRepeat() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.primary)
            Scrubber()
        }
    }

    private func modeToggle(_ label: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: systemImage, action: action)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
            .accessibilityValue(isOn ? "On" : "Off")
            .help(label)
    }

    // MARK: The rest

    private var trailing: some View {
        HStack(spacing: 12) {
            Group {
                paneButton("Lyrics", systemImage: "quote.bubble", face: .lyrics)
                paneButton("Queue", systemImage: "list.bullet", face: .queue)
                SoundOutputButton()
                Button("Mini Player", systemImage: "pip.enter") { openWindow(id: MiniPlayerWindow.id) }
                    .foregroundStyle(.secondary)
                    .help("Mini Player")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .font(.system(size: 14))
            VolumeControl()
                .frame(width: 120)
        }
    }

    private func paneButton(_ label: String, systemImage: String, face: PlayerPanes.Face) -> some View {
        let isOn = panes.isShowing(face)
        return Button(label, systemImage: systemImage) {
            withAnimation(.snappy) { panes.toggle(face) }
        }
        .foregroundStyle(isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.secondary))
        .accessibilityValue(isOn ? "Open" : "Closed")
        .help(label)
    }
}

/// The bar's title: goes to the song's album (Apple Music's link).
private struct AlbumLink: View {
    let song: Song

    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        Button {
            guard let albumID = song.albumID else { return }
            openRoute(.album(Album(id: albumID, name: song.album ?? "")))
        } label: {
            Text(song.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .disabled(song.albumID == nil)
        .accessibilityHint(song.albumID == nil ? "" : "Go to Album")
        .help(song.album ?? "")
    }
}

/// The time played, the scrubber and the time left (the iPhone's `PlaybackProgress` times); the song's place moves
/// only on release, and a drag held over the next song's start seeks nothing (`ScrubDrag`).
private struct Scrubber: View {
    @Environment(PlayerModel.self) private var player
    @State private var drag = ScrubDrag()

    var body: some View {
        let duration = max(player.duration, 0)
        let shown = drag.position ?? min(player.position, duration)
        let length = max(duration, 1)
        HStack(spacing: 8) {
            Text(PlayerTime.format(shown)).frame(width: 44, alignment: .trailing)
            // The iPhone's thumb-less bar (M9, D332); seeks on release.
            BoldTrack(
                value: shown / length,
                label: "Seek",
                fill: Palette.barFill,
                track: Palette.barTrack,
                restHeight: 4,
                activeHeight: 8,
                targetHeight: 16,
                keyStep: min(5 / length, 1),
                onChanged: { new in drag.move(to: new * length, song: player.currentSong?.id) },
                onEnded: { end in
                    if let seconds = drag.end(at: end * length, song: player.currentSong?.id) {
                        player.seek(to: seconds)
                    }
                },
                onCancelled: { _ in drag.cancel() }
            )
            .disabled(duration <= 0)
            .allowsHitTesting(duration > 0)
            .accessibilityLabel("Seek")
            .accessibilityValue("\(PlayerTime.format(shown)) of \(PlayerTime.format(duration))")
            .onChange(of: player.currentSong?.id) { drag.songChanged() }
            Text(PlayerTime.remaining(position: shown, duration: duration)).frame(width: 48, alignment: .leading)
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// The app's own volume (M0: a Mac has no system volume view to dress), with a mute button (Flutter's desktop bar).
struct VolumeControl: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        HStack(spacing: 6) {
            Button {
                player.toggleMute()
            } label: {
                Image(systemName: player.volume == 0 ? "speaker.slash.fill" : (player.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                    .frame(width: 18)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(player.volume == 0 ? "Unmute" : "Mute")
            .help(player.volume == 0 ? "Unmute" : "Mute")
            BoldTrack(
                value: player.volume,
                label: "Volume",
                fill: Palette.barFill,
                track: Palette.barTrack,
                restHeight: 4,
                activeHeight: 8,
                targetHeight: 16,
                onChanged: { player.setVolume($0) },
                onEnded: { player.setVolume($0) }
            )
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int((player.volume * 100).rounded())) percent")
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

extension View {
    /// Room under a column's content for the player bar (M10, D336). The bar is the window's bottom inset, but the
    /// split view's columns are AppKit's and don't pass that safe area on: every page's scroll view reached the
    /// window's bottom edge, its end under the bar. Each column (the sidebar, the page, the right-hand pane) takes the
    /// bar's height as its own bottom safe area instead, so a `ScrollView`, `List` or `Table` ends above the bar (their
    /// scroll views get it as a content inset) and a page that doesn't scroll keeps clear of it. The window passes 0
    /// while no song is there or the full player covers it.
    func playerBarRoom(_ height: CGFloat) -> some View {
        safeAreaPadding(.bottom, height)
    }
}
