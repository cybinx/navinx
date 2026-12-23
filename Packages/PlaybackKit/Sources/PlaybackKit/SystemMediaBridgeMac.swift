// The Mac's bridge (M1): the same API as the iPhone's (`SystemMediaBridge.swift`), with `NSImage` covers.
#if os(macOS)
@preconcurrency import AVFoundation
import AppKit
@preconcurrency import MediaPlayer
import SubsonicKit

/// Connects the player to macOS: Control Center's Now Playing and its buttons, the media keys (F7–F9,
/// headphone buttons, AirPods), the output device going away, and the Mac going to sleep. The Mac has no
/// audio session: nothing to set up or activate, and no interruptions to hear.
@MainActor
public final class SystemMediaBridge {
    private let player: PlayerModel
    private let artwork: @MainActor (Song) async -> NSImage?
    private var artworkSongID: String?
    private var artworkImage: NSImage?
    private var artworkTask: Task<Void, Never>?
    private let outputWatch = OutputDeviceWatch()
    private var sleepObserver: (any NSObjectProtocol)?

    /// - Parameter artwork: finds a song's cover for Control Center.
    public init(player: PlayerModel, artwork: @escaping @MainActor (Song) async -> NSImage?) {
        self.player = player
        self.artwork = artwork
        // `player.activateSession` stays nil: there is no session on the Mac.
        player.onNowPlayingChange = { [weak self] in self?.update() }
        registerRemoteCommands()
        publishModes()
        outputWatch.onOutputLost = { [weak self] in self?.player.handleOutputLost() }
        outputWatch.start()
        observeSleep()
    }

    isolated deinit {
        outputWatch.stop()
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
    }

    // MARK: What's showing

    private func update() {
        publishModes()
        guard let song = player.currentSong else {
            artworkTask?.cancel()
            artworkSongID = nil
            artworkImage = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        if song.id != artworkSongID {
            artworkSongID = song.id
            artworkImage = nil
            loadArtwork(for: song)
        }
        publish(song)
    }

    /// macOS doesn't read the playback state from the audio as iOS does: without `playbackState` set on
    /// every change, Control Center and the media keys never pick the app.
    private func publish(_ song: Song) {
        var info = NowPlayingInfo.make(
            song: song,
            duration: player.duration,
            position: player.position,
            // Waiting for audio, the clock holds still (the buttons still show playing).
            isPlaying: player.isPlaying && !player.isLoading,
            speed: player.playbackSpeed
        )
        if let artworkImage {
            info[MPMediaItemPropertyArtwork] = Self.makeArtwork(artworkImage)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = player.isPlaying ? .playing : .paused
    }

    /// The current song's cover again: a better one came (N110). The one showing stays until it's here.
    public func reloadArtwork() {
        guard let song = player.currentSong, song.id == artworkSongID else { return }
        loadArtwork(for: song)
    }

    private func loadArtwork(for song: Song) {
        artworkTask?.cancel()
        artworkTask = Task {
            let image = await artwork(song)
            guard !Task.isCancelled, song.id == artworkSongID, let image else { return }
            artworkImage = image
            if let current = player.currentSong { publish(current) }
        }
    }

    /// What the system's repeat and shuffle state says: the player's.
    private func publishModes() {
        let center = MPRemoteCommandCenter.shared()
        center.changeRepeatModeCommand.currentRepeatType = switch player.repeatMode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
        center.changeShuffleModeCommand.currentShuffleType = player.isShuffled ? .items : .off
    }

    /// `nonisolated`, because the system asks for the image off the main thread. `NSImage` isn't
    /// `Sendable`; the cover is never changed after it's loaded, so it's handed over in a box.
    private nonisolated static func makeArtwork(_ image: NSImage) -> MPMediaItemArtwork {
        let cover = LoadedCover(image)
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in cover.image }
    }

    // MARK: The media keys and Control Center's buttons (the iPhone's set)

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // No skip-by-seconds buttons, which would replace next and previous.
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false

        Self.register(center.playCommand) { [weak self] in self?.player.play() }
        Self.register(center.pauseCommand) { [weak self] in self?.player.pause() }
        Self.register(center.togglePlayPauseCommand) { [weak self] in self?.player.playOrPause() }
        Self.register(center.stopCommand) { [weak self] in self?.player.stop() }
        Self.register(center.nextTrackCommand) { [weak self] in self?.player.skipNext() }
        Self.register(center.previousTrackCommand) { [weak self] in self?.player.skipPrevious() }
        Self.registerSeek(center.changePlaybackPositionCommand) { [weak self] seconds in
            self?.player.seek(to: seconds)
        }
        Self.registerRepeat(center.changeRepeatModeCommand) { [weak self] mode in
            self?.player.changeRepeat(mode)
        }
        Self.registerShuffle(center.changeShuffleModeCommand) { [weak self] isOn in
            self?.player.toggleShuffle(forceValue: isOn)
        }
    }

    // `nonisolated`: the commands arrive off the main thread.
    private nonisolated static func register(
        _ command: MPRemoteCommand,
        _ action: @escaping @MainActor @Sendable () -> Void
    ) {
        command.isEnabled = true
        command.addTarget { @Sendable _ in
            Task { @MainActor in action() }
            return .success
        }
    }

    private nonisolated static func registerSeek(
        _ command: MPChangePlaybackPositionCommand,
        _ action: @escaping @MainActor @Sendable (TimeInterval) -> Void
    ) {
        command.isEnabled = true
        command.addTarget { @Sendable event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor in action(seconds) }
            return .success
        }
    }

    private nonisolated static func registerRepeat(
        _ command: MPChangeRepeatModeCommand,
        _ action: @escaping @MainActor @Sendable (RepeatMode) -> Void
    ) {
        command.isEnabled = true
        command.addTarget { @Sendable event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
            let mode: RepeatMode = switch event.repeatType {
            case .off: .off
            case .one: .one
            default: .all
            }
            Task { @MainActor in action(mode) }
            return .success
        }
    }

    private nonisolated static func registerShuffle(
        _ command: MPChangeShuffleModeCommand,
        _ action: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        command.isEnabled = true
        command.addTarget { @Sendable event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
            let isOn = event.shuffleType != .off
            Task { @MainActor in action(isOn) }
            return .success
        }
    }

    // MARK: Sleep

    /// The Mac going to sleep pauses, as when the headphones go, and nothing resumes on wake: a long
    /// sleep leaves the stream's connection dead, and the next Play reloads the song where it was.
    private func observeSleep() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.player.handleOutputLost() }
        }
    }
}

/// A loaded cover, handed to the system's thread.
private struct LoadedCover: @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}
#endif
