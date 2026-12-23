import Foundation

/// What the engine tells the player.
public enum AudioEngineEvent: Sendable, Equatable {
    case position(TimeInterval)
    case duration(TimeInterval)
    /// Whether it's playing or trying to. False means it stopped, perhaps by the system's doing.
    case playing(Bool)
    case buffering(Bool)
    /// The queued next item has taken over, by itself or through `advanceToNext`.
    case advanced
    /// The last item finished, with nothing queued after it.
    case ended
    /// The current item can't play. `isNetwork`: for a network reason (the connection lost, no network,
    /// C68), which the player gets over by loading the song again once the network is back.
    case failed(String, isNetwork: Bool = false)
}

/// How the next song overlaps the current one's end (C19, D88).
public struct Crossfade: Sendable, Equatable {
    /// Wall-clock seconds the two songs sound together. It starts `length × speed` song-seconds
    /// before the current song's end, so it lasts as long at any speed (D94).
    public var length: TimeInterval
    /// The current song's listed length, for when its audio doesn't say.
    public var listedDuration: TimeInterval

    public init(length: TimeInterval, listedDuration: TimeInterval) {
        self.length = length
        self.listedDuration = listedDuration
    }
}

/// What the engine plays: a song's address (a stream or a downloaded file), and what's known of it.
public struct SongSource: Sendable, Equatable {
    /// What the bytes at `url` are (N91), for the engine's decoders.
    public enum Kind: Sendable, Equatable {
        /// A downloaded song's file.
        case file
        /// The server's stream of the file as it is, with what the server listed of it (either may be nil).
        case untouched(suffix: String?, contentType: String?)
        /// A stream the server may transcode: the format asked for (nil when the server picks it, a bit rate
        /// alone) and the song's listed length (a transcode's own length can be unknown or wrong).
        case transcoded(format: String?, listedDuration: TimeInterval?)
    }

    public var url: URL
    public var kind: Kind
    /// The song's own gain (ReplayGain and its settings, as a multiplier; 1 for none), apart from the player's
    /// volume (N91). The player still sets the engine's `volume` to the two together; the engine bakes this one into
    /// the song's samples (a crossfade mixes two songs at their own gains, N95).
    public var gain: Float
    /// The original file's suffix in the server's listing, for a stream the server may transcode: it sends the original
    /// when that's within the bit rate asked for (N97, D413).
    public var originalSuffix: String?
    /// The song's length in the server's listing: shown for a file that doesn't say its own exactly (an MP3 without a
    /// Xing header, N124). A transcode has its own (`Kind.transcoded`).
    public var listedDuration: TimeInterval?

    /// `kind` nil: a file for a file address, else an untouched stream nothing is known of.
    public init(url: URL, kind: Kind? = nil, gain: Float = 1, originalSuffix: String? = nil, listedDuration: TimeInterval? = nil) {
        self.url = url
        self.kind = kind ?? (url.isFileURL ? .file : .untouched(suffix: nil, contentType: nil))
        self.gain = gain
        self.originalSuffix = originalSuffix
        self.listedDuration = listedDuration
    }

    /// The same song from the same place, whatever is known of it: `kind` follows from the address and the
    /// song, and a gain changed in Settings mustn't make a lined-up song a new one (N91).
    public static func == (lhs: SongSource, rhs: SongSource) -> Bool {
        lhs.url == rhs.url
    }

    /// The same stream of the same song (N128): `==`, whatever the login's salt and token (`s`, `t`), which every
    /// address of a token login gets anew (`SubsonicClient.url`). Another song, quality, format, server or account is
    /// another stream.
    public func isSameStream(as other: SongSource) -> Bool {
        if url == other.url { return true }
        guard !url.isFileURL, !other.url.isFileURL, let mine = Self.withoutSalt(url), let theirs = Self.withoutSalt(other.url) else {
            return false
        }
        return mine == theirs
    }

    private static func withoutSalt(_ url: URL) -> URLComponents? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = components.queryItems?.filter { $0.name != "t" && $0.name != "s" }
        return components
    }
}

extension SongSource.Kind {
    /// A stream asked for with `stream`'s options: untouched, or what the server may transcode.
    static func stream(
        _ stream: TranscodingSettings.StreamOptions, suffix: String?, contentType: String?, listedDuration: TimeInterval?
    ) -> SongSource.Kind {
        arrivesUntouched(stream)
            ? .untouched(suffix: suffix, contentType: contentType)
            : .transcoded(format: stream.format, listedDuration: listedDuration)
    }

    /// `format=raw` is always the original file. A bit rate (with any other format, or none, when the server picks
    /// one) can have the server transcode, so it counts as transcoded. No options at all: the original.
    static func arrivesUntouched(_ stream: TranscodingSettings.StreamOptions) -> Bool {
        if let format = stream.format?.lowercased() { return format == "raw" }
        return stream.maxBitRate == nil
    }
}

/// The audio itself, behind a protocol so the player's logic is tested without sound.
///
/// It holds at most two items: the current one, and the next one, for a gapless change or (with a
/// `Crossfade`) an overlap.
@MainActor
public protocol AudioEngine: AnyObject {
    var onEvent: (@MainActor (AudioEngineEvent) -> Void)? { get set }
    /// Asked when a song can't be played as it is (N97): what to play in its place, or nil for nothing, when it fails
    /// (`.failed`) as any song does. For the current song, which goes on in the stand-in where it stands, and
    /// (`isCurrent` false) for the one lined up next.
    var standIn: (@MainActor (SongSource, _ isCurrent: Bool) -> SongSource?)? { get set }
    /// True when an item is loaded, so `play` has something to play.
    var hasItem: Bool { get }
    var volume: Float { get set }

    /// Replaces everything with `source`, starting at `start` seconds, paused.
    func load(_ source: SongSource, start: TimeInterval, next: SongSource?)
    /// Replaces the queued next item. With a `crossfade`, the next song starts before the current one
    /// ends and the two overlap, reporting `.advanced` as the overlap starts; with none, the change is
    /// gapless.
    func setNext(_ source: SongSource?, crossfade: Crossfade?)
    /// Moves to the queued next item at once. It reports `.advanced` before returning.
    func advanceToNext()
    /// Plays, the volume rising from silence over `fadeIn` seconds (0: at once).
    func play(fadeIn: TimeInterval)
    /// Pauses, the volume falling over `fadeOut` seconds first (0: at once). While it falls the engine
    /// reports nothing playing, so the player shows paused at once.
    func pause(fadeOut: TimeInterval)
    /// Stops and unloads everything.
    func stop()
    func seek(to seconds: TimeInterval)
    /// Playback speed (1 is normal) and whether the pitch stays where it is (a time-stretch) or
    /// follows the speed (like a record played faster). Kept across `load` and the next items, and
    /// never starts a paused player.
    func setRate(_ rate: Float, preservesPitch: Bool)
    /// Where the current song is now, in song-seconds, read from the player's own clock between its
    /// 4 Hz `.position` ticks (for the equalizer bars, C20). Nil when the engine can't say.
    var currentTime: TimeInterval? { get }
    /// The system's media services restarted, which kills every player: builds new ones, keeping the
    /// volume and speed, with nothing loaded (as after `stop`).
    func resetMediaServices()
    /// ReplayGain's settings changed (N95): the current song's gain and the next one's, as multipliers. They're
    /// baked into the samples, so what's queued goes in again.
    func setSongGains(current: Float, next: Float?)
    /// N103 (D388): an interruption began or the route changed, so the system may have thrown away what the engine
    /// had handed it without saying so: the song goes in again from where it stands at the next Play.
    func outputDisturbed(_ why: String)
}

extension AudioEngine {
    public var currentTime: TimeInterval? { nil }
    /// An engine with nothing of the system's to rebuild only stops.
    public func resetMediaServices() { stop() }
    public func setSongGains(current: Float, next: Float?) {}
    public func outputDisturbed(_ why: String) {}
    /// A gapless next item, or none.
    public func setNext(_ source: SongSource?) { setNext(source, crossfade: nil) }
    public func play() { play(fadeIn: 0) }
    public func pause() { pause(fadeOut: 0) }
}
