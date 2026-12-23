// The iPhone's bridge (the Mac's is `SystemMediaBridgeMac.swift`, the same API with `NSImage` covers).
#if os(iOS)
@preconcurrency import AVFoundation
@preconcurrency import MediaPlayer
import SubsonicKit
import UIKit

/// Connects the player to iOS: the audio session, the lock screen and Control Center (what's showing
/// and its buttons), and interruptions and route changes. Flutter: `audio_service` and `audio_session`.
@MainActor
public final class SystemMediaBridge {
    private let player: PlayerModel
    private let artwork: @MainActor (Song) async -> UIImage?
    /// Brings what was playing last to the player, signing in first (N125, the app's): Play from headphones or the car
    /// with nothing in the player. It doesn't play it: the player does, if that's still wanted (N127).
    public var playFromNothing: (@MainActor () async -> Void)?
    private var artworkSongID: String?
    private var artworkImage: UIImage?
    private var artworkTask: Task<Void, Never>?
    private var sessionTokens: [NotificationCenter.ObservationToken] = []
    private var routeObserver: (any NSObjectProtocol)?
    private var interruptionObserver: (any NSObjectProtocol)?
    private var resetObserver: (any NSObjectProtocol)?

    /// - Parameter artwork: finds a song's cover for the lock screen.
    public init(player: PlayerModel, artwork: @escaping @MainActor (Song) async -> UIImage?) {
        self.player = player
        self.artwork = artwork
        Self.setUpSession()
        player.activateSession = { Self.activateSession() }
        player.onNowPlayingChange = { [weak self] in self?.update() }
        observeSession()
        registerRemoteCommands()
        publishModes()
    }

    isolated deinit {
        sessionTokens.forEach(NotificationCenter.default.removeObserver)
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let resetObserver { NotificationCenter.default.removeObserver(resetObserver) }
    }

    /// Plays with the silent switch on, and in the background. Flutter: `AudioSessionConfiguration.music`.
    private static func setUpSession() {
        // N87, for everyone since N89 (D367): the long-form policy the own engine's renderer needs for buffered
        // AirPlay 2 and CarPlay (no category options go with it; the lock screen's info and buttons it asks for
        // are published below as always). Where the system refuses it, the session is set up as before.
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            return
        } catch {
            PlaybackLog.log.error("session: long-form policy refused (\(PlaybackLog.describe(error), privacy: .public))")
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    /// Before audio starts. A refusal (the app in the background while another app or the car holds the
    /// audio, say) used to go unseen; it's logged (N90), with where the app stood and where the sound goes.
    private static func activateSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            PlaybackLog.log.error("""
                session: activation refused (\(PlaybackLog.describe(error), privacy: .public); app \(appState, privacy: .public); \
                output \(outputs, privacy: .public))
                """)
        }
    }

    /// The app's state, for the log.
    private static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    /// Where the sound goes, as the ports' kinds (`CarAudio`, `Speaker`, `BluetoothA2DPOutput`, `AirPlay`…), never
    /// their names (a car's or a speaker's name can be a person's), for the log.
    private static var outputs: String {
        let kinds = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
        return kinds.isEmpty ? "none" : kinds.joined(separator: ",")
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

    /// What the system's repeat and shuffle buttons show (CarPlay, the lock screen): the player's.
    private func publishModes() {
        let center = MPRemoteCommandCenter.shared()
        center.changeRepeatModeCommand.currentRepeatType = switch player.repeatMode {
        case .off: .off
        case .one: .one
        case .all: .all
        }
        center.changeShuffleModeCommand.currentShuffleType = player.isShuffled ? .items : .off
    }

    /// `nonisolated`, because the system asks for the image off the main thread: a closure made on
    /// the main actor would crash there.
    private nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }

    // MARK: The lock screen's buttons

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // The same set as Flutter: no skip-by-seconds buttons, which would replace next and previous.
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false

        // N103: each press in the log (the lock screen, the car, Siri, headphones all come this way), so a stuck song
        // can be read against what was pressed.
        Self.register(center.playCommand, "play") { [weak self] in self?.play() }
        Self.register(center.pauseCommand, "pause") { [weak self] in self?.player.pause() }
        Self.register(center.togglePlayPauseCommand, "play/pause") { [weak self] in
            guard let self else { return }
            player.isPlaying ? player.pause() : play()
        }
        Self.register(center.stopCommand, "stop") { [weak self] in self?.player.stop() }
        Self.register(center.nextTrackCommand, "next") { [weak self] in self?.player.skipNext() }
        Self.register(center.previousTrackCommand, "previous") { [weak self] in self?.player.skipPrevious() }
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

    /// Play. With nothing in the player (the system started the app for this press, with no window), it's made ready
    /// first (`playFromNothing`).
    private func play() {
        if let playFromNothing { player.play(after: playFromNothing) } else { player.play() }
    }

    // `nonisolated`, for the same reason as `makeArtwork`.
    private nonisolated static func register(
        _ command: MPRemoteCommand,
        _ name: String,
        _ action: @escaping @MainActor @Sendable () -> Void
    ) {
        command.isEnabled = true
        command.addTarget { @Sendable _ in
            PlaybackLog.log.notice("remote: \(name, privacy: .public)")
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

    // MARK: Interruptions and route changes

    private func observeSession() {
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default
        // iOS 27's messages; iOS 26 has only the classic notification below (C72).
        if #available(iOS 27.0, *) {
            sessionTokens = [
                center.addObserver(of: session, for: .didBecomeInactive) { [weak self] message in
                    // N103: every one in the log, the app's own deactivations too.
                    switch message.deactivationResult {
                    case .systemInterruption(let context):
                        PlaybackLog.log.notice("session: became inactive (system interruption, reason \(context.reason.rawValue, privacy: .public))")
                        self?.player.handleInterruptionBegan()
                    case .appDeactivated:
                        PlaybackLog.log.notice("session: became inactive (the app's own)")
                    @unknown default:
                        PlaybackLog.log.notice("session: became inactive (unknown)")
                    }
                },
                center.addObserver(of: session, for: .resumptionRecommendation) { [weak self] message in
                    let resumes = message.recommendation == .shouldResume
                    PlaybackLog.log.notice("session: resumption recommended (shouldResume \(resumes, privacy: .public))")
                    self?.player.handleInterruptionEnded(shouldResume: resumes)
                },
                center.addObserver(of: session, for: .didBecomeActive) { _ in
                    PlaybackLog.log.notice("session: became active")
                },
            ]
        }
        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
            let isLost = SystemMediaBridge.isOutputLost(notification.userInfo)
            Task { @MainActor in
                // N90: where the sound went (the car connecting is one), for the log; N103: why, by name.
                let name = SystemMediaBridge.routeChangeName(reason)
                PlaybackLog.log.notice("""
                    session: route changed (\(name, privacy: .public), reason \(reason, privacy: .public); now \
                    \(SystemMediaBridge.outputs, privacy: .public); playing \(self?.player.isPlaying ?? false, privacy: .public))
                    """)
                if isLost {
                    self?.player.handleOutputLost()
                } else {
                    // N103: the system may have thrown away what the own engine had enqueued; the next Play refills.
                    self?.player.handleRouteChanged("route changed: \(name)")
                }
            }
        }
        // The system's media services restarted: every player and the session's set-up are gone.
        resetObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                PlaybackLog.log.error("session: media services were reset")
                SystemMediaBridge.setUpSession()
                self?.player.handleMediaServicesReset()
            }
        }
        // iOS 27 deprecated this for the two above, but the simulator can't fake a phone call, so
        // they're unproven here. The player copes with hearing the same thing twice. Check on the
        // first phone build; if the new ones arrive, this stays for iOS 26 alone (see `docs/gotchas.md`).
        // Read by `SessionInterruption` below (tested in `AudioSessionTests`).
        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let change = SessionInterruption(userInfo: notification.userInfo)
            Task { @MainActor in
                if let change { PlaybackLog.log.notice("session: interruption \(String(describing: change), privacy: .public)") }
                switch change {
                case .began: self?.player.handleInterruptionBegan()
                case .ended(let shouldResume): self?.player.handleInterruptionEnded(shouldResume: shouldResume)
                case nil: break
                }
            }
        }
    }

    /// A route change's reason by name, for the log (N103).
    nonisolated static func routeChangeName(_ raw: UInt) -> String {
        switch AVAudioSession.RouteChangeReason(rawValue: raw) {
        case .newDeviceAvailable: "new device"
        case .oldDeviceUnavailable: "old device gone"
        case .categoryChange: "category change"
        case .override: "override"
        case .wakeFromSleep: "wake from sleep"
        case .noSuitableRouteForCategory: "no suitable route"
        case .routeConfigurationChange: "configuration change"
        case .unknown: "unknown"
        default: "other"
        }
    }

    /// Headphones came out, or the Bluetooth speaker went away.
    nonisolated static func isOutputLost(_ userInfo: [AnyHashable: Any]?) -> Bool {
        guard let raw = userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return false }
        return AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
    }
}

/// What the older interruption notification says.
enum SessionInterruption: Equatable, Sendable {
    case began
    case ended(shouldResume: Bool)

    init?(userInfo: [AnyHashable: Any]?) {
        guard let raw = userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return nil }
        switch type {
        case .began:
            self = .began
        case .ended:
            let options = AVAudioSession.InterruptionOptions(
                rawValue: userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            )
            self = .ended(shouldResume: options.contains(.shouldResume))
        @unknown default:
            return nil
        }
    }
}
#endif
