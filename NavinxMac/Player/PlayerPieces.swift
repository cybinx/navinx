import AppCore
import AppKit
import PlaybackKit
import SubsonicKit
import SwiftUI

// The iPhone's now playing pieces (`Navinx/Player/NowPlayingPieces.swift`, `SongMenus.swift`) as Mac copies, with
// the iPhone's texts and `AppCore`'s logic (D316): its file leans on UIKit (the system volume view, gestures).

/// Flutter `MarqueeText` (the iPhone's `ScrollingLabel`): a line too long for its space waits 2 s, scrolls at
/// 30 pt/s, waits 2 s and starts over.
struct ScrollingLabel: View {
    let text: String
    let font: Font

    private static let gap: CGFloat = 40
    private static let speed: CGFloat = 30

    @State private var textWidth: CGFloat = 0
    @State private var spaceWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private struct Layout: Hashable {
        let text: String
        let textWidth: CGFloat
        let spaceWidth: CGFloat
    }

    var body: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { spaceWidth = $0 }
            .overlay(alignment: .leading) {
                Text(text)
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { textWidth = $0 }
                    .offset(x: -offset)
            }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(text)
            .task(id: Layout(text: text, textWidth: textWidth, spaceWidth: spaceWidth)) { await scroll() }
    }

    private func scroll() async {
        offset = 0
        guard spaceWidth > 0, textWidth > spaceWidth else { return }
        let distance = textWidth + Self.gap - spaceWidth
        let duration = distance / Self.speed
        do {
            while true {
                try await Task.sleep(for: .seconds(2))
                withAnimation(.linear(duration: duration)) { offset = distance }
                try await Task.sleep(for: .seconds(duration + 2))
                offset = 0
            }
        } catch {}
    }
}

/// Flutter `PlaybackProgressSlider` (the iPhone's `PlaybackProgress`): the bold bar, seeking when released, with
/// the time played and the time left under it. A drag held over the next song's start seeks nothing (`ScrubDrag`).
struct PlaybackProgress: View {
    var ink: Color = .white

    @Environment(PlayerModel.self) private var player
    @State private var drag = ScrubDrag()

    var body: some View {
        let length = player.duration > 0 ? player.duration : 1
        let shown = drag.position ?? player.position

        VStack(spacing: 4) {
            BoldTrack(
                value: shown / length,
                label: "Seek",
                onChanged: { new in drag.move(to: new * length, song: player.currentSong?.id) },
                onEnded: { end in
                    if let seconds = drag.end(at: end * length, song: player.currentSong?.id) {
                        player.seek(to: seconds)
                    }
                },
                onCancelled: { _ in drag.cancel() }
            )
            .onChange(of: player.currentSong?.id) { drag.songChanged() }
            HStack {
                Text(PlayerTime.format(shown))
                Spacer()
                Text(PlayerTime.remaining(position: shown, duration: player.duration))
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(ink.opacity(0.7))
        }
    }
}

/// The iPhone's `VolumeBar` look (D211: the old bar, speakers on both sides), moving the app's own volume
/// (`PlayerModel.setVolume`, M0: a Mac has no system volume view to dress). The bar is the scrubber's.
struct VolumeBar: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        HStack(spacing: 8) {
            speaker("speaker.fill")
            BoldTrack(
                value: player.volume,
                label: "Volume",
                onChanged: { player.setVolume($0) },
                onEnded: { player.setVolume($0) }
            )
            speaker("speaker.wave.3.fill")
        }
    }

    private func speaker(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.5))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// Flutter `_buildStarRatingRow` (C22, D91; the iPhone's `RatingStars`): five stars for the current song, a click
/// sets that many, a click on the current rating clears it.
struct RatingStars: View {
    var isCompact = false
    var ink: Color = .white

    @Environment(PlayerModel.self) private var player
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let rating = player.currentSong?.userRating ?? 0
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    rate(star == rating ? 0 : star)
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: isCompact ? 14 : 18, weight: .medium))
                        .foregroundStyle(star <= rating ? Color(hex: 0xFFB800) : ink.opacity(0.38))
                        .frame(width: isCompact ? 24 : 36, height: isCompact ? 22 : 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(star) \(star == 1 ? "star" : "stars")")
                .accessibilityAddTraits(star <= rating ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rating")
        .accessibilityValue("\(rating) of 5")
    }

    private func rate(_ stars: Int) {
        guard let id = player.currentSong?.id else { return }
        Task {
            do {
                try await player.setRating(songID: id, rating: stars)
            } catch {
                toasts.show("Failed to set rating: \(error.localizedDescription)")
            }
        }
    }
}

/// Flutter `NowPlayingMoreMenu` (the iPhone's `NowPlayingMoreItems`): the sleep timer, the playback speed with
/// "Preserve pitch", and Song Info for the playing song (C35, D87, D142).
struct NowPlayingMoreItems: View {
    @Environment(PlayerModel.self) private var player
    @Environment(SongSheets.self) private var sheets

    private var status: String {
        switch player.sleepTimerChoice {
        case .off:
            return "Off"
        case .whenSongEnds:
            return "End of Song"
        case .minutes:
            let left = Int(max(player.sleepTimerDeadline?.timeIntervalSinceNow ?? 0, 0).rounded(.up))
            return "\(left / 60):" + String(format: "%02d", left % 60)
        }
    }

    var body: some View {
        let _ = player.sleepTimerDeadline == nil ? 0 : player.position
        Menu {
            Picker("Sleep Timer", selection: Binding(
                get: { player.sleepTimerChoice },
                set: { player.armSleepTimer($0) }
            )) {
                Text("Off").tag(SleepTimerChoice.off)
                ForEach([5, 10, 15, 30], id: \.self) { minutes in
                    Text("\(minutes) min").tag(SleepTimerChoice.minutes(minutes))
                }
                Text("End of Song").tag(SleepTimerChoice.whenSongEnds)
            }
            .pickerStyle(.inline)
        } label: {
            Label {
                Text("Sleep Timer")
                Text(status)
            } icon: {
                Image(systemName: "timer")
            }
        }
        Menu {
            Picker("Playback Speed", selection: Binding(
                get: { player.playbackSpeed },
                set: { player.changeSpeed($0) }
            )) {
                ForEach(PlayerModel.speedChoices, id: \.self) { speed in
                    Text(Self.speedLabel(speed)).tag(speed)
                }
            }
            .pickerStyle(.inline)
            Section {
                Toggle(isOn: Binding(
                    get: { player.preservesPitch },
                    set: { player.setPreservesPitch($0) }
                )) {
                    Text("Preserve pitch")
                    Text("Keep original pitch when changing speed")
                }
            }
        } label: {
            Label {
                Text("Playback Speed")
                if player.playbackSpeed != 1 { Text(Self.speedLabel(player.playbackSpeed)) }
            } icon: {
                Image(systemName: "gauge.with.dots.needle.67percent")
            }
        }
        if let song = player.currentSong {
            Section {
                Button("Song Info", systemImage: "info.circle") { sheets.infoSong = player.latest(song) }
            }
        }
    }

    /// "0.75×", "1×", "1.5×": Apple's sign, no trailing zeros (D87).
    static func speedLabel(_ speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// Flutter `AddToMenu`'s rows (the iPhone's `AddToItems`, D41): Add to Playlist, and Favorites with Flutter's
/// messages and its silence on failure.
struct AddToItems: View {
    let song: Song

    @Environment(PlayerModel.self) private var player
    @Environment(SongSheets.self) private var sheets
    @Environment(ToastCenter.self) private var toasts

    var body: some View {
        let song = player.latest(song)
        Button("Add to Playlist", systemImage: "text.badge.plus") {
            sheets.playlistRequest = PlaylistRequest(song: song, title: "Select Playlist")
        }
        Button(
            song.starred ? "Remove from Favorites" : "Add to Favorites",
            systemImage: song.starred ? "heart.fill" : "heart"
        ) {
            Task {
                if (try? await player.toggleFavorite(for: song)) != nil {
                    toasts.show(song.starred ? "Remove from Favorites" : "Add to Favorites")
                }
            }
        }
    }
}

/// The covers the full player draws, found in memory without waiting (the iPhone's `NowPlayingCovers`, C15, D76).
@MainActor
enum NowPlayingCovers {
    static let coverPixels = 800

    /// The downloaded file first, so it shows offline too.
    static func url(for coverArt: String?, client: SubsonicClient?) -> URL? {
        OfflineCovers.shared.file(for: coverArt) ?? client?.coverArtURL(coverArt, size: coverPixels)
    }

    static func cached(for coverArt: String?, client: SubsonicClient?) -> NSImage? {
        guard let url = url(for: coverArt, client: client) else { return nil }
        return ArtworkCache.shared.cached(url: url, maxPixel: coverPixels)
    }
}
