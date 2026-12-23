@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Navinx's own playback engine (N87; the only one since N97): an `AudioEngine` that fetches a song's bytes
/// itself (`SongBytes`, over the app's own session for every server), decodes them (a `SongDecoder`, chosen by what
/// the bytes are) and plays them through a sample-buffer renderer (`RendererOutput`), the output that keeps buffered
/// AirPlay 2 and CarPlay. It starts as the bytes arrive, seeks by byte range to the exact sample, and joins the next
/// song sample after sample (gapless).
///
/// A song it can't play is asked for in another form (`standIn`: the server's copy or transcode) before it fails.
///
/// Other speeds, with the pitch kept or not, play here since N93 (`setRate`). Crossfade since N95: one renderer
/// can't overlap two songs, so the feed mixes them before they go in (`SongOverlap`), and each song's ReplayGain is
/// baked into its samples (`LoadedSong.gain`); the renderer's volume is only the player's volume and the fades.
@MainActor
public final class SampleEngine: AudioEngine {
    public var onEvent: (@MainActor (AudioEngineEvent) -> Void)?
    public var standIn: (@MainActor (SongSource, _ isCurrent: Bool) -> SongSource?)?
    /// Called before a new sound output starts (N90): the player makes the audio session active again, since a
    /// renderer that failed most likely did for want of it (a start in the background, an interruption).
    var onNewOutput: (@MainActor () -> Void)?

    private var line: SampleLine
    private let usesReceiver: Bool
    private let connections: any FeedConnections
    private let events: AsyncStream<SampleLineEvent>
    private let eventsEnd: AsyncStream<SampleLineEvent>.Continuation
    private var listener: Task<Void, Never>?

    private var current: LoadedSong?
    /// The song lined up next, handed to the feed.
    private var nextLoaded: LoadedSong?
    /// The song lined up next, not yet fetched: it waits for the current song to be fetched (C105, `NextLineUp`).
    private var pendingNext: SongSource?
    /// N95: how the song lined up next comes in (nil: a gapless join).
    private var nextFade: Crossfade?
    /// N95: the song before the current one, still read by the feed for the overlap the current one came in over.
    private var fadingOut: LoadedSong?
    /// The ReplayGain baked into what's sounding of the current song: the player's volume, which carries the
    /// current song's gain, is divided by it, so the renderer plays at the player's volume alone (N95).
    private var soundingGain: Float = 1
    /// A change of ReplayGain's settings goes into the samples a moment after the last one (a slider moving).
    private var gainRefresh: Task<Void, Never>?
    static let gainRefreshDelay: Duration = .milliseconds(500)
    /// Tests: every buffer the feed sends, on every sound output.
    var watchForTests: (@Sendable (SampleLine.Sent) -> Void)? {
        didSet { line.watch.withLock { [watchForTests] in $0 = watchForTests } }
    }
    /// Tests: the decoder for a song, in place of its own (nil: its own).
    var decoderForTests: ((SongSource) -> (any SongDecoder)?)?
    /// Tests (N128): how a stream's dropped connection is tried again, in place of the standard rule.
    var retryForTests: FeedRetry?
    /// Tests (N128): called as the feed starts to wait for what's queued to play, after a network failure.
    var playOutWatchForTests: (@Sendable () -> Void)? {
        didSet { line.playOutWatch.withLock { [playOutWatchForTests] in $0 = playOutWatchForTests } }
    }
    private var run: Task<Void, Never>?
    private var generation = 0
    /// Which of the timeline's segments is the current song.
    private var playedIndex = 0
    /// Where the song stands while nothing is on the timeline (a load or a seek under way).
    private var heldPosition: TimeInterval = 0
    private var wantsPlay = false
    /// The clock is stopped because the samples ran out; it goes on when there are enough again.
    private var isHeld = false
    private var hasFailed = false
    private var isFlushPending = false
    /// The songs the clock has passed are being told (N125): what the player asks for meanwhile doesn't look again.
    private var isAdvancing = false
    private var ticker: Task<Void, Never>?
    private var tickCount = 0
    private var lastPlaying: Bool? = false
    private var lastBuffering: Bool? = false
    /// New sound outputs made by themselves for the song playing (N90): at most `automaticRenewals`, then the
    /// song fails as any other, and the next start (Play, a tap, Next) makes a new one again.
    private var renewalsForThisSong = 0
    /// New sound outputs made since the engine was (tests, the log).
    private(set) var outputRenewals = 0
    static let automaticRenewals = 1

    /// N103 (D388): the system may have thrown away what's enqueued without saying so (an interruption, a route
    /// change): the next Play puts the song in again from where it stands instead of only starting the clock.
    private var refillsAtPlay = false
    /// N103: the output going silent with nothing said (`OutputWatch`), looked for at every tick while playing.
    private var outputWatch = OutputWatch()
    /// Times the song playing was put in again by itself after its output went silent (a new output for a clock
    /// standing still, a refill for a feed that ended): at most `automaticRecoveries`, then it's told as a stop
    /// (Play goes on), never a loop.
    private var recoveriesForThisSong = 0
    static let automaticRecoveries = 2
    /// Times the song was put in again from where it stood (Play after an interruption, a system flush, the watch;
    /// tests, the log).
    private(set) var refillCount = 0
    /// The wall clock the watch counts on.
    private let wallStart = ContinuousClock.now

    /// The speed and pitch mode asked for (N93), given to every new sound output (N90's renewal, a
    /// media-services reset) before anything is enqueued on it.
    private var speed: Float = 1
    private var pitchAlgorithm = SampleEngine.pitchAlgorithm(preservesPitch: true)
    private var gain: Float = 1
    private var fadeLevel: Float = 1
    private var fadeTask: Task<Void, Never>?
    private var pendingFadeIn: TimeInterval?
    private var isFadingOut = false

    /// The clock is held when less than this is enqueued ahead of it, and runs again at `resumeLead`. Wall
    /// seconds: on the song's timeline both grow with a speed above 1× (`lead(_:)`), so a tick still comes
    /// before the samples run out.
    static let stallLead: TimeInterval = 0.05
    static let resumeLead: TimeInterval = 1
    static let tickLength: Duration = .milliseconds(50)

    public convenience init() {
        self.init(usesReceiver: true, connections: FeedSession.shared)
    }

    /// `usesReceiver` false: iOS 26's renderer calls on iOS 27 too (tests).
    init(usesReceiver: Bool, connections: any FeedConnections = FeedSession.shared) {
        self.usesReceiver = usesReceiver
        self.connections = connections
        let (events, eventsEnd) = AsyncStream.makeStream(of: SampleLineEvent.self)
        self.events = events
        self.eventsEnd = eventsEnd
        line = SampleLine(usesReceiver: usesReceiver) { eventsEnd.yield($0) }
        line.output.pitchAlgorithm = pitchAlgorithm
        listener = Task { [weak self, events] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
    }

    isolated deinit {
        eventsEnd.finish()
        listener?.cancel()
        ticker?.cancel()
        fadeTask?.cancel()
        gainRefresh?.cancel()
        run?.cancel()
        line.output.hold()
        line.output.flush()
        current?.bytes.close()
        nextLoaded?.bytes.close()
        fadingOut?.bytes.close()
    }

    // MARK: What it says about itself

    public var hasItem: Bool { current != nil }

    public var volume: Float {
        get { gain }
        set {
            gain = newValue
            applyVolume()
        }
    }

    public var currentTime: TimeInterval? {
        guard current != nil else { return nil }
        let now = line.output.time
        let index = playedIndex
        let place: TimeInterval? = line.timeline.withLock { timeline in
            guard timeline.segments.indices.contains(index) else { return nil }
            let segment = timeline.segments[index]
            var end = timeline.enqueuedThrough
            if index + 1 < timeline.segments.count { end = min(end, timeline.segments[index + 1].start) }
            let played = max(0, (min(now, end) - segment.start).seconds)
            return Double(segment.frame) / Double(segment.sampleRate) + played
        }
        return place ?? heldPosition
    }

    /// Whether the clock is running with samples under it, the song lined up next has been handed to the
    /// feed, and which renderer calls are in use: for the tests.
    var isSoundingNow: Bool { line.output.isRunning && line.timeline.withLock { $0.isStarted } }
    var hasNextItem: Bool { nextLoaded != nil }
    /// N95: the clock is inside a crossfade: the current song came in over the one before and is still mixed with it.
    var isOverlapping: Bool {
        let now = line.output.time
        let index = playedIndex
        return line.timeline.withLock { timeline in
            guard timeline.segments.indices.contains(index), let until = timeline.segments[index].mixedUntil else { return false }
            return now < until
        }
    }
    var isNextPending: Bool { pendingNext != nil }
    var isUsingReceiver: Bool { line.output.usesReceiver }
    /// The sound output's clock speed while it runs, and its pitch mode (N93; tests).
    var outputSpeed: Float { line.output.speed }
    var outputPitchAlgorithm: AVAudioTimePitchAlgorithm { line.output.pitchAlgorithm }
    /// The clock's rate now (0 when held or paused; tests).
    var clockRate: Float { line.output.synchronizer.rate }
    /// The renderer's volume (N95; tests): the player's volume and the fades, the song's gain being in its samples.
    var outputVolume: Float { line.output.volume }
    /// How often a send has waited for the renderer's room, through iOS 26's calls (N125; tests).
    var roomWaits: Int { line.output.roomWaits.withLock { $0 } }
    /// Where the clock stands on the timeline (N95; tests).
    var timelineTime: TimeInterval { line.output.time.seconds }
    /// How often the system threw away what was enqueued and it went in again (tests, the live check).
    private(set) var systemFlushCount = 0
    /// Each request the current song's bytes took, by its first byte (the live check).
    var currentRequests: [Int64] { current?.bytes.requests ?? [] }
    /// How many of the current song's bytes came from a head fetched ahead (N89; the live check).
    var currentHeadLength: Int64 { current?.bytes.headLength ?? 0 }

    // MARK: Commands

    public func load(_ source: SongSource, start: TimeInterval, next nextSource: SongSource?) {
        cancelFade()
        fadeLevel = 1
        applyVolume()
        let old = current
        let oldNext = nextLoaded
        nextLoaded = nil
        pendingNext = nil
        let loaded: LoadedSong
        if let old, old.source.isSameStream(as: source), Self.isReusable(old) {
            // The same song again (C68's reload, a media-services reset): its bytes are kept.
            // N128: the same stream, whatever its salt and token: each address has its own, so with a token login
            // this never held, and a song all fetched needed the network again.
            old.bytes.revive()
            old.gain = source.gain
            loaded = old
        } else if let oldNext, oldNext.source.isSameStream(as: source), Self.isReusable(oldNext) {
            oldNext.gain = source.gain
            loaded = oldNext
        } else {
            loaded = makeSong(source)
        }
        if let old, old !== loaded { old.bytes.close() }
        if let oldNext, oldNext !== loaded { oldNext.bytes.close() }
        current = loaded
        nextFade = nil
        wantsPlay = false
        hasFailed = false
        renewalsForThisSong = 0
        recoveriesForThisSong = 0
        lastPlaying = nil
        lastBuffering = nil
        begin(loaded, at: max(start, 0))
        setNext(nextSource, crossfade: nil)
    }

    /// With a `crossfade` (N95) the song comes in over the current one's last `length × speed` song seconds,
    /// mixed by the feed; without, the join is gapless. The same song with another crossfade (a setting, the
    /// speed) is laid in again, taking back what's queued of the old overlap.
    public func setNext(_ source: SongSource?, crossfade: Crossfade?) {
        settle()
        guard current != nil else { return }
        let fade = source == nil ? nil : crossfade.flatMap { $0.length > 0 ? $0 : nil }
        if let source, source == nextLoaded?.source || (nextLoaded == nil && source == pendingNext) {
            guard fade != nextFade else { return }
            nextFade = fade
            if let loaded = nextLoaded { replaceNext(with: loaded) }
            return
        }
        nextFade = fade
        if let old = nextLoaded {
            nextLoaded = nil
            replaceNext(with: nil)
            old.bytes.close()
        }
        pendingNext = source
        lineUpNextIfDue()
    }

    public func advanceToNext() {
        settle()
        // Next pressed before the song lined up was handed over: it's handed over now.
        lineUpNextIfDue(now: true)
        guard let next = nextLoaded, let old = current else { return }
        if isFadingOut {
            cancelFade()
            isFadingOut = false
        }
        nextLoaded = nil
        nextFade = nil
        current = next
        hasFailed = false
        renewalsForThisSong = 0
        recoveriesForThisSong = 0
        if old !== next { old.bytes.close() }
        begin(next, at: 0)
        onEvent?(.advanced)
    }

    public func play(fadeIn: TimeInterval) {
        guard let current, !hasFailed else { return }
        wantsPlay = true
        cancelFade()
        isFadingOut = false
        // N90: a renderer that failed while nothing was being enqueued (paused, an interruption, the car
        // connecting) would start a clock with no sound: a new one, from where the song stands.
        let restartsAt: TimeInterval? = line.output.isBroken ? (currentTime ?? heldPosition) : nil
        if restartsAt != nil { renewOutput("found failed at play") }
        if fadeIn > 0 {
            if isSoundingNow {
                // Back up from wherever a fade-out had got to.
                ramp(to: 1, over: fadeIn * Double(1 - fadeLevel))
            } else {
                fadeLevel = 0
                pendingFadeIn = fadeIn
            }
        } else {
            fadeLevel = 1
        }
        applyVolume()
        if let restartsAt {
            begin(current, at: restartsAt)
            startTicker()
            return
        }
        // N103: after an interruption or a route change the system may have thrown away what was enqueued without a
        // word, and a feed that has ended (whatever ended it) brings nothing more: starting the clock alone would
        // play silence, or hold for ever. The song goes in again from where it stands.
        let isPlaced = line.timeline.withLock { !$0.segments.isEmpty }
        if isPlaced, refillsAtPlay || isFeedEnded {
            refill(refillsAtPlay ? "Play after an interruption or a route change" : "Play with the feed ended")
            startTicker()
            lineUpNextIfDue()
            return
        }
        let isStarted = line.timeline.withLock { $0.isStarted }
        if isStarted, !isHeld { startClock() }
        report(playing: true, buffering: !isStarted || isHeld)
        startTicker()
        lineUpNextIfDue()
    }

    /// A pause inside a crossfade ends it (N95): the incoming song goes in again alone
    /// from where it stands, so Play carries on with it at its full level; with a fade-out, both fade first.
    public func pause(fadeOut: TimeInterval) {
        settle()
        wantsPlay = false
        cancelFade()
        guard fadeOut > 0, isSoundingNow, fadeLevel > 0 else {
            isFadingOut = false
            line.output.hold()
            report(playing: false, buffering: false)
            endOverlap()
            return
        }
        // The player shows paused at once; the sound follows.
        isFadingOut = true
        report(playing: false, buffering: false)
        ramp(to: 0, over: fadeOut * Double(fadeLevel)) { [weak self] in
            guard let self else { return }
            isFadingOut = false
            guard !wantsPlay else { return }
            line.output.hold()
            settle()
            endOverlap()
        }
    }

    /// Inside a crossfade (N95): the current song from where it stands, alone, on an empty timeline.
    private func endOverlap() {
        guard let current, !hasFailed, isOverlapping else { return }
        begin(current, at: currentTime ?? heldPosition)
    }

    public func stop() {
        cancelFade()
        gainRefresh?.cancel()
        gainRefresh = nil
        isFadingOut = false
        fadeLevel = 1
        applyVolume()
        wantsPlay = false
        hasFailed = false
        pendingNext = nil
        nextFade = nil
        clearTimeline()
        current?.bytes.close()
        nextLoaded?.bytes.close()
        current = nil
        nextLoaded = nil
        ticker?.cancel()
        ticker = nil
        report(playing: false, buffering: false)
    }

    public func seek(to seconds: TimeInterval) {
        settle()
        guard let current else { return }
        heldPosition = max(seconds, 0)
        // A failed song stays as it is: the model loads it again at the place sought (C68).
        guard !hasFailed else { return }
        begin(current, at: heldPosition)
    }

    /// N93: the synchronizer's clock runs at `rate` (the timeline stays in song time, so `currentTime` and
    /// every song-time rule hold); the renderer stretches the sound (`pitchAlgorithm`).
    /// A change of speed alone takes effect at once, playing or not. A change of pitch mode is made with the
    /// clock held and what's enqueued thrown away, then the song goes in again from where it stands (as a seek
    /// does): Apple's header warns that changing it under a running clock may drop the rate to 0.
    public func setRate(_ rate: Float, preservesPitch: Bool) {
        let algorithm = Self.pitchAlgorithm(preservesPitch: preservesPitch)
        let speedChanged = rate != speed
        speed = rate
        line.output.speed = rate
        guard algorithm != pitchAlgorithm else {
            if line.output.isRunning { line.output.run() }
            // N95: a crossfade lined up is laid out in song time at the speed playing: laid in again at the new one.
            settle()
            if speedChanged, nextFade != nil, let next = nextLoaded, !hasFailed { replaceNext(with: next) }
            return
        }
        pitchAlgorithm = algorithm
        settle()
        guard let current, !hasFailed, line.timeline.withLock({ !$0.segments.isEmpty }) else {
            // Nothing on the timeline (none loaded, a load or seek still opening the song, a failed song): the
            // clock is held already; set now, and the run under way flushes before it enqueues.
            line.output.hold()
            line.output.pitchAlgorithm = algorithm
            return
        }
        let place = currentTime ?? heldPosition
        // The run under way is no longer the one meant before the flush (N103): a send it cancels isn't the system's.
        generation += 1
        let mine = generation
        line.timeline.withLock { $0.generation = mine }
        line.output.hold()
        line.output.flush()
        line.output.pitchAlgorithm = algorithm
        begin(current, at: place)
    }

    /// The renderer's pitch mode: the pitch kept
    /// (a time-stretch) or following the speed (like a record played faster).
    static func pitchAlgorithm(preservesPitch: Bool) -> AVAudioTimePitchAlgorithm {
        preservesPitch ? .spectral : .varispeed
    }

    /// After a media-services reset the renderer is dead: a new one, with the old one's volume, speed and pitch mode.
    public func resetMediaServices() {
        stop()
        line.retire()
        line = makeLine()
        applyOutputSettings()
    }

    private func makeLine() -> SampleLine {
        let made = SampleLine(usesReceiver: usesReceiver) { [eventsEnd] in eventsEnd.yield($0) }
        made.watch.withLock { [watchForTests] in $0 = watchForTests }
        made.playOutWatch.withLock { [playOutWatchForTests] in $0 = playOutWatchForTests }
        return made
    }

    /// A new sound output gets what the old one had (volume, speed, pitch mode) before anything goes in.
    private func applyOutputSettings() {
        line.output.pitchAlgorithm = pitchAlgorithm
        line.output.speed = speed
        applyVolume()
    }

    /// The clock's lead `seconds` of wall time as song seconds at the speed playing (never less than at 1×).
    private func lead(_ seconds: TimeInterval) -> TimeInterval {
        seconds * Double(max(speed, 1))
    }

    /// N90: the renderer failed, and a failed renderer stays failed ("terminal status from which recovery is
    /// not always possible", Apple's header). Before N90 the engine kept it for the life of the app, so every
    /// song after failed too until Navinx was closed and opened again. Now a new renderer and synchronizer
    /// take over (the timeline emptied); the caller starts the song on them.
    private func renewOutput(_ why: String) {
        outputRenewals += 1
        PlaybackLog.log.notice("own engine: new sound output (\(why, privacy: .public); \(self.outputRenewals) since launch)")
        clearTimeline()
        line.retire()
        line = makeLine()
        // N93: the new output plays at the speed and in the pitch mode asked for.
        applyOutputSettings()
        onNewOutput?()
    }

    /// The renderer failed under the song playing: a new one, and the song from where it stands, once; failing
    /// again on the new one, the song fails as any other (no loop), and the next start renews it again.
    /// True when the song goes on.
    private func outputFailed() -> Bool {
        guard let current, renewalsForThisSong < Self.automaticRenewals else {
            PlaybackLog.log.error("own engine: the sound output failed again; the song stops")
            return false
        }
        renewalsForThisSong += 1
        let place = currentTime ?? heldPosition
        renewOutput("failed under a song")
        begin(current, at: place)
        return true
    }

    // MARK: Silence with nothing said (N103, D388)

    /// The system may have thrown away what's enqueued (an interruption began, the route changed): the next Play
    /// puts the song in again from where it stands. Told by the player for every interruption and route change.
    public func outputDisturbed(_ why: String) {
        guard current != nil else { return }
        refillsAtPlay = true
        PlaybackLog.log.notice("own engine: output disturbed (\(why, privacy: .public)); the next Play refills")
    }

    /// The feed has ended with the song unfinished: nothing more will come.
    private var isFeedEnded: Bool {
        line.timeline.withLock { $0.isStarted && !$0.isFinished } && !line.isFeeding
    }

    /// The song goes in again from where it stands, on the same output.
    private func refill(_ why: String) {
        settle()
        guard let current, !hasFailed else { return }
        refillCount += 1
        let place = currentTime ?? heldPosition
        PlaybackLog.log.notice("own engine: refill from \(place, format: .fixed(precision: 1), privacy: .public) s (\(why, privacy: .public))")
        begin(current, at: place)
    }

    /// The output went silent under a playing song (`OutputWatch`).
    private func outputWentSilent(_ verdict: OutputWatch.Verdict) {
        guard let current else { return }
        let place = currentTime ?? heldPosition
        let what = switch verdict {
        case .stoppedBySystem: "the system stopped the clock"
        case .clockStandsStill: "the clock stood still for \(Int(OutputWatch.stillAfter)) s"
        case .feedEnded: "the feed ended with the song unfinished"
        case .fine: "nothing"
        }
        PlaybackLog.log.error("own engine: \(what, privacy: .public) at \(place, format: .fixed(precision: 1), privacy: .public) s while playing")
        guard verdict != .stoppedBySystem, recoveriesForThisSong < Self.automaticRecoveries else {
            // Told as a stop of the system's, the player shows paused, an interruption's
            // end resumes it, and Play goes on from here (refilled).
            PlaybackLog.log.notice("own engine: told as a stop; Play goes on from here")
            wantsPlay = false
            refillsAtPlay = true
            cancelFade()
            line.output.hold()
            report(playing: false, buffering: false)
            return
        }
        recoveriesForThisSong += 1
        if verdict == .clockStandsStill {
            // Nothing is rendered: a new renderer and synchronizer, the session asked for first, as N90 does.
            renewOutput("the clock stood still")
            begin(current, at: place)
        } else {
            refill("the feed ended with the song unfinished")
        }
    }

    /// Tests: the renderer fails as it would on its own.
    func breakOutputForTests() {
        line.output.breakForTests()
    }

    /// Tests (N103): the system throws away what's enqueued (an interruption, a route change), as `RendererOutput`
    /// says for each set of calls.
    func flushAsTheSystemWouldForTests() {
        line.output.flushAsTheSystemWouldForTests()
    }

    /// Tests (N103): the system stops the clock by itself, as Apple's header says it does at an interruption.
    func stopClockAsTheSystemWouldForTests() {
        line.output.synchronizer.rate = 0
    }

    /// Tests (N103): the clock stands still with its rate running (a renderer rendering nothing).
    func freezeClockForTests() {
        line.output.freezeClockForTests()
    }

    /// Tests (N103): the feed ends with nothing said and nothing more coming.
    func endFeedForTests() {
        run?.cancel()
    }

    // MARK: The feed

    private func makeSong(_ source: SongSource) -> LoadedSong {
        LoadedSong(source, connections: connections, retry: retryForTests ?? .standard, decoder: decoderForTests?(source))
    }

    private static func isReusable(_ loaded: LoadedSong) -> Bool {
        switch loaded.bytes.trouble {
        case nil, .network: true
        default: false
        }
    }

    /// Empties the timeline and stops the clock; the run under way ends.
    @discardableResult
    private func clearTimeline() -> (generation: Int, old: Task<Void, Never>?) {
        if let fading = fadingOut, fading !== current {
            fading.bytes.close()
        }
        fadingOut = nil
        generation += 1
        let mine = generation
        playedIndex = 0
        isHeld = false
        isFlushPending = false
        line.timeline.withLock { timeline in
            timeline = SampleTimeline()
            timeline.generation = mine
        }
        let old = run
        old?.cancel()
        run = nil
        line.output.hold()
        // A send waiting for room ends with the flush.
        line.output.flush()
        return (mine, old)
    }

    /// Starts `loaded` at `seconds` on an empty timeline: the run before ends first, so nothing of it
    /// lands after the flush.
    private func begin(_ loaded: LoadedSong, at seconds: TimeInterval) {
        if isFadingOut {
            cancelFade()
            isFadingOut = false
        }
        // N90: never a start on a renderer that has failed (it was kept for the app's life before).
        if line.output.isBroken { renewOutput("found failed at a start") }
        heldPosition = seconds
        // Everything goes in afresh (N103): nothing thrown away unseen is left to refill.
        refillsAtPlay = false
        outputWatch.reset()
        let (mine, old) = clearTimeline()
        // What goes in from here is baked at the song's gain now (N95).
        soundingGain = loaded.gain
        applyVolume()
        // The song lined up next stays lined up through a seek, or a flush of the system's, as it comes in.
        if let next = nextLoaded, next !== loaded {
            let fade = feedFade
            line.timeline.withLock {
                $0.next = next
                $0.nextFade = fade
            }
        }
        if wantsPlay { report(playing: true, buffering: true) }
        run = Task.detached { [line] in
            await old?.value
            line.output.flush()
            line.output.rewind()
            await line.run(.start(loaded, at: seconds), generation: mine)
        }
    }

    /// Hands the song lined up next to the feed once it's due (`NextLineUp`), or at once (`now`).
    private func lineUpNextIfDue(now: Bool = false) {
        guard let source = pendingNext, let current, nextLoaded == nil, !hasFailed else { return }
        let bytes = current.bytes
        // A crossfade needs the song by the start of its overlap, which the feed reaches up to 30 s earlier (N95).
        guard now || NextLineUp.isDue(
            currentIsFile: bytes.isFile, isFetched: bytes.isHere(from: 0), position: currentTime, duration: knownDuration,
            overlap: feedFade?.seconds ?? 0
        ) else { return }
        pendingNext = nil
        let loaded = makeSong(source)
        nextLoaded = loaded
        loaded.bytes.warmUp()
        // Found out early, the stand-in for a song this engine can't play is lined up in time.
        Task.detached { [eventsEnd] in
            do {
                _ = try await SongOpening.watched(loaded) { try await loaded.decoder.open() }
            } catch {
                if Self.asksStandIn(for: loaded.source, PlayTrouble(error)) { eventsEnd.yield(.nextUnplayable(loaded)) }
            }
        }
        replaceNext(with: loaded)
    }

    private var knownDuration: TimeInterval? {
        let index = playedIndex
        let seconds = line.timeline.withLock { $0.segments.indices.contains(index) ? $0.segments[index].duration : 0 }
        return seconds > 0 ? seconds : nil
    }

    /// N95: the crossfade lined up, as the feed lays it out: in song time at the speed playing.
    private var feedFade: SampleTimeline.Fade? {
        nextFade.map { SampleTimeline.Fade(seconds: $0.length * Double(speed), listedDuration: $0.listedDuration) }
    }

    /// How far ahead of the playhead a crossfade lined up late (its overlap's start passed) starts, in wall seconds:
    /// far enough for AirPlay 2 to take back what's queued after it (nearer, the system refuses and everything goes
    /// in again from the playhead, with a gap while the receiver fills).
    static let takeBackLead: TimeInterval = 3

    /// Tells the feed which song comes next. Before the feed has reached the current song's end, that's
    /// only a note; once the old next song's samples are in (on AirPlay 2 long before they sound), they
    /// are taken back from the join on and the new one goes in there.
    ///
    /// N95: a crossfade also needs the current song's last seconds. Mixed with the old next song, or queued
    /// alone where the new one is to come in over them, they're taken back from the overlap's start
    /// (`flush(fromSourceTime:)`), and the feed reads the current song again from there (`.tail`). An overlap
    /// whose start has passed already starts a few seconds ahead of the playhead, over what's left, as today's
    /// engine starts one late (`takeBackLead`).
    private func replaceNext(with next: LoadedSong?) {
        enum Standing {
            case noted
            case rejoin(at: CMTime, flushes: Bool)
            /// Always with a flush: the run being replaced may have a buffer on its way past `at`.
            case retail(at: CMTime, frame: Int64)
        }
        let index = playedIndex
        let fade = next == nil ? nil : feedFade
        let now = line.output.time
        let later = now + CMTime(seconds: lead(Self.takeBackLead), preferredTimescale: 1_000_000)
        let standing: Standing = line.timeline.withLock { timeline in
            var found: Standing = .noted
            var foundTime: CMTime?
            let current = timeline.segments.indices.contains(index) ? timeline.segments[index] : nil
            if timeline.segments.count > index + 1, let current {
                let later = timeline.segments[index + 1]
                found = later.mixedUntil == nil
                    ? .rejoin(at: later.start, flushes: true)
                    : .retail(at: later.start, frame: current.frame(at: later.start))
                foundTime = later.start
            } else if timeline.isJoining, let current {
                found = timeline.joinMixes
                    ? .retail(at: timeline.joinTime, frame: current.frame(at: timeline.joinTime))
                    : .rejoin(at: timeline.joinTime, flushes: false)
                foundTime = timeline.joinTime
            } else if timeline.isFinished, let end = timeline.endTime, next != nil || timeline.failedNext != nil {
                found = .rejoin(at: end, flushes: false)
                foundTime = end
            }
            // The new song's overlap, where what's queued of the current song must change for it.
            if let fade, let current, current.sampleRate > 0 {
                let frames = Int64((current.duration * Double(current.sampleRate)).rounded())
                let format = SongFormat(sampleRate: current.sampleRate, channels: 1, channelLayout: 0, frameCount: frames)
                let queued = current.frame(at: timeline.enqueuedThrough)
                // N125: the current song's own way in over the one before isn't all in yet. It's never broken off: the
                // feed finds the new song when it has mixed it.
                let isComingIn = current.mixedUntil.map { timeline.enqueuedThrough < $0 } ?? false
                // Within a second of what's queued, the feed may be sending a buffer over the overlap's start already:
                // taken back too.
                if let mixStart = SongOverlap.startFrame(
                    format, seconds: fade.seconds, listedDuration: fade.listedDuration, notBefore: current.fadeInFrames
                ), !isComingIn, mixStart < queued + Int64(current.sampleRate) {
                    // Still ahead of the playhead: from its start, or what's queued if that's sooner (the system may
                    // refuse so near, and everything goes in again from the playhead). Behind it already: a little
                    // ahead, over what's left.
                    let from = mixStart > current.frame(at: now)
                        ? min(mixStart, queued)
                        : max(current.frame, current.fadeInFrames, min(current.frame(at: later), queued))
                    let time = current.time(ofFrame: from)
                    if foundTime == nil || time < foundTime! {
                        found = .retail(at: time, frame: from)
                    }
                }
            }
            if case .noted = found {
                timeline.next = next
                timeline.nextFade = fade
                // A song that failed to open for an overlap still waited to fail at the end: it's no longer next.
                timeline.failedNext = nil
            }
            return found
        }
        let boundary: CMTime, flushes: Bool, plan: SampleLine.Plan
        switch standing {
        case .noted: return
        case .rejoin(let at, let flush):
            (boundary, flushes, plan) = (at, flush, .join(at: at))
        case .retail(let at, let frame):
            (boundary, flushes, plan) = (at, true, .tail(at: at, frame: frame))
        }
        generation += 1
        let mine = generation
        line.timeline.withLock { timeline in
            timeline.generation = mine
            timeline.next = next
            timeline.nextFade = fade
            timeline.isFinished = false
            timeline.endTime = nil
            timeline.failedNext = nil
            timeline.isJoining = false
            timeline.joinMixes = false
            if timeline.segments.count > index + 1 { timeline.segments.removeSubrange((index + 1)...) }
            timeline.enqueuedThrough = min(timeline.enqueuedThrough, boundary)
        }
        let old = run
        old?.cancel()
        run = Task.detached { [line, eventsEnd] in
            await old?.value
            if flushes, !(await line.output.flush(from: boundary)) {
                // Too near the playhead to take back: everything goes in again from where the song is.
                eventsEnd.yield(.systemFlush(why: "a take-back too near the playhead"))
                return
            }
            await line.run(plan, generation: mine)
        }
    }

    // MARK: ReplayGain (N95)

    /// ReplayGain's settings changed: the songs' gains as they now are. What's queued goes in again from the
    /// playhead at the new gains, a moment after the last change (a slider moving); meanwhile the volume makes up
    /// the difference for the current song.
    public func setSongGains(current currentGain: Float, next nextGain: Float?) {
        settle()
        guard let current else { return }
        var changed = current.gain != currentGain
        current.gain = currentGain
        if let nextGain {
            if let next = nextLoaded, next.gain != nextGain {
                next.gain = nextGain
                changed = true
            }
            pendingNext?.gain = nextGain
        }
        guard changed else { return }
        gainRefresh?.cancel()
        gainRefresh = Task { [weak self] in
            try? await Task.sleep(for: SampleEngine.gainRefreshDelay)
            guard let self, !Task.isCancelled else { return }
            gainRefresh = nil
            settle()
            guard let current = self.current, !hasFailed, line.timeline.withLock({ !$0.segments.isEmpty }) else { return }
            begin(current, at: currentTime ?? heldPosition)
        }
    }

    private func handle(_ event: SampleLineEvent) {
        switch event {
        case .placed(let mine, let duration, let position):
            guard mine == generation, current != nil else { return }
            if duration > 0 { onEvent?(.duration(duration)) }
            onEvent?(.position(position))
            lineUpNextIfDue()
        case .started(let mine):
            // Or told by the run before the song lined up next took its place (N123: a seek to the very end): the timeline
            // is the same, started, and nothing says so again. A new timeline isn't started.
            guard mine == generation || line.timeline.withLock({ $0.isStarted }), current != nil else { return }
            if wantsPlay {
                startClock()
                report(playing: true, buffering: false)
            }
        case .failed(let mine, let trouble, let song):
            // Told already (N125): the tick and the feed can both find one failure of the output.
            guard mine == generation, current != nil, !hasFailed else { return }
            if trouble.isStaleHead {
                startAgainWithoutStaleHeads()
                return
            }
            settle()
            guard mine == generation, current != nil, !hasFailed else { return }
            if let song, song === nextLoaded, !trouble.isNetwork, !trouble.isOutput {
                // The feed is up to 30 s ahead: the song lined up next stopped, not the one playing (N97).
                replaceUnplayableNext(song, trouble)
                return
            }
            if trouble.isOutput, outputFailed() { return }
            if let song, song !== current, song !== nextLoaded, !trouble.isOutput {
                // The song before, still fading out: the current one goes on alone from here.
                refill("the song fading out couldn't be read")
                return
            }
            if goOnInStandIn(trouble) { return }
            if let place = currentTime { onEvent?(.position(place)) }
            fail(trouble)
        case .nextUnplayable(let loaded):
            guard loaded === nextLoaded else { return }
            replaceUnplayableNext(loaded, PlayTrouble(message: "Not playable here", isUnplayable: true))
        case .systemFlush(let why):
            // Several in a row (a route change sends more than one) are one.
            guard !isFlushPending, current != nil, !hasFailed else { return }
            isFlushPending = true
            systemFlushCount += 1
            PlaybackLog.log.notice("own engine: system flush (\(why, privacy: .public); \(self.wantsPlay ? "playing" : "paused", privacy: .public))")
            Task { [weak self] in
                guard let self, isFlushPending, current != nil, !hasFailed else { return }
                isFlushPending = false
                refill("a system flush")
            }
        }
    }

    // MARK: What plays in place of a song that can't (N97)

    /// Whether something else may play in place of `source` after `trouble`: a stream only when it isn't for this
    /// engine at all (the server's error in place of a song, say, stops it, D365); a downloaded file whatever is wrong
    /// with it, since the server's copy may be whole.
    nonisolated private static func asksStandIn(for source: SongSource, _ trouble: PlayTrouble) -> Bool {
        guard !trouble.isNetwork, !trouble.isOutput, !trouble.isStaleHead else { return false }
        return trouble.isUnplayable || source.url.isFileURL
    }

    /// The current song goes on in its stand-in from where it stands, playing or paused as it was, with the song lined
    /// up next lined up again. False when there's none: the song fails.
    private func goOnInStandIn(_ trouble: PlayTrouble) -> Bool {
        guard let current, Self.asksStandIn(for: current.source, trouble),
              let other = standIn?(current.source, true), other != current.source else { return false }
        let place = currentTime ?? heldPosition
        let wasPlaying = wantsPlay
        let (next, fade, fadeIn) = (nextLoaded?.source ?? pendingNext, nextFade, pendingFadeIn ?? 0)
        load(other, start: place, next: nil)
        setNext(next, crossfade: fade)
        if wasPlaying { play(fadeIn: fadeIn) }
        return true
    }

    /// The song lined up next can't be played as it is: its stand-in is lined up instead. With none it's no longer
    /// lined up: the current song plays to its end, and the player then starts the next one, which fails as the
    /// current song.
    private func replaceUnplayableNext(_ loaded: LoadedSong, _ trouble: PlayTrouble) {
        let fade = nextFade
        nextLoaded = nil
        nextFade = nil
        replaceNext(with: nil)
        loaded.bytes.close()
        guard Self.asksStandIn(for: loaded.source, trouble),
              let other = standIn?(loaded.source, false), other != loaded.source else { return }
        setNext(other, crossfade: fade)
    }

    /// N89: a head fetched ahead turned out to be of another file than the server's (it's thrown away): the
    /// song it belonged to gets fresh bytes from the server. The current song starts again from its top; a song
    /// lined up next is lined up again, and the current one goes on from where it is.
    private func startAgainWithoutStaleHeads() {
        settle()
        guard let current else { return }
        if let next = nextLoaded, next.bytes.trouble == .staleHead {
            let fresh = makeSong(next.source)
            nextLoaded = fresh
            next.bytes.close()
            fresh.bytes.warmUp()
        }
        if current.bytes.trouble == .staleHead {
            let fresh = makeSong(current.source)
            current.bytes.close()
            self.current = fresh
            begin(fresh, at: 0)
        } else {
            begin(current, at: currentTime ?? heldPosition)
        }
    }

    // MARK: The clock

    private func startClock() {
        line.output.run()
        if let length = pendingFadeIn {
            pendingFadeIn = nil
            ramp(to: 1, over: length)
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: SampleEngine.tickLength)
                guard let self, !Task.isCancelled else { return }
                guard wantsPlay || isFadingOut else {
                    ticker = nil
                    return
                }
                tick()
            }
        }
    }

    /// Catches up with the clock now: a command must find the song that is sounding.
    private func settle() {
        guard current != nil, !hasFailed else { return }
        advanceIfDue()
    }

    private struct Glance {
        var segments: [SampleTimeline.Segment]
        var through: CMTime
        var isStarted: Bool
        var isFinished: Bool
        var endTime: CMTime?
        var failedNext: SampleTimeline.FailedNext?
    }

    private func glance() -> Glance {
        line.timeline.withLock {
            Glance(
                segments: $0.segments, through: $0.enqueuedThrough, isStarted: $0.isStarted, isFinished: $0.isFinished,
                endTime: $0.endTime, failedNext: $0.failedNext
            )
        }
    }

    /// Moves to the song the clock has reached, and tells of it. False when the timeline has ended.
    @discardableResult
    private func advanceIfDue() -> Bool {
        guard !isAdvancing else { return true }
        isAdvancing = true
        defer { isAdvancing = false }
        var seen = glance()
        while true {
            guard seen.isStarted, !seen.segments.isEmpty else { return true }
            let now = line.output.time
            // N125: paused at the timeline's start (a scrub into an overlap, say), nothing has sounded: the song sought
            // stays the current one until Play.
            guard wantsPlay || now > .zero else { return true }
            guard playedIndex + 1 < seen.segments.count, seen.segments[playedIndex + 1].start <= now else {
                guard seen.isFinished, let end = seen.endTime, now >= end else { return true }
                break
            }
            playedIndex += 1
            let reached = seen.segments[playedIndex]
            adopt(reached.loaded, overOld: reached.mixedUntil != nil)
            if reached.duration > 0, current === reached.loaded { onEvent?(.duration(reached.duration)) }
            // N125: the player, told, has lined up the song after it (or loaded another): the timeline isn't the one
            // looked at before. Going on with the old look ended it, and skipped the next songs.
            seen = glance()
        }
        if let failed = seen.failedNext {
            // The song lined up next takes over, and fails, unless something else plays in its place (N97). The timeline
            // first: the player lines up the song after it as it's told, which looks here again.
            clearTimeline()
            heldPosition = 0
            adopt(failed.loaded)
            if !goOnInStandIn(failed.trouble) { fail(failed.trouble) }
        } else {
            finish()
        }
        return false
    }

    /// `loaded`, lined up until now, is the current song.
    /// `overOld`: it came in over the old one's end (a crossfade), whose bytes the feed may still be reading for
    /// the mix: they're closed when the timeline is next emptied or another song takes over.
    private func adopt(_ loaded: LoadedSong, overOld: Bool = false) {
        let old = current
        current = loaded
        // A whole song played on this output since: a later failure may renew it again.
        renewalsForThisSong = 0
        recoveriesForThisSong = 0
        soundingGain = loaded.gain
        if nextLoaded === loaded {
            nextLoaded = nil
            nextFade = nil
        }
        if let fading = fadingOut, fading !== loaded {
            fading.bytes.close()
            fadingOut = nil
        }
        if let old, old !== loaded {
            if overOld { fadingOut = old } else { old.bytes.close() }
        }
        onEvent?(.advanced)
    }

    private func tick() {
        guard current != nil, !hasFailed else { return }
        // N90: the renderer failed while the feed had nothing to enqueue (it's 30 s ahead): no send hears it.
        if line.output.isBroken {
            if !outputFailed() { fail(PlayTrouble(message: "The audio output failed", isOutput: true)) }
            return
        }
        guard advanceIfDue() else { return }
        refreshSettledDuration()
        let seen = glance()
        guard seen.isStarted, !seen.segments.isEmpty else {
            outputWatch.reset()
            return
        }
        let ahead = (seen.through - line.output.time).seconds
        if wantsPlay, !isHeld, !seen.isFinished, ahead < lead(Self.stallLead) {
            // Running dry: the clock holds where the samples stop.
            isHeld = true
            line.output.hold()
            report(playing: true, buffering: true)
        } else if isHeld, ahead >= lead(Self.resumeLead) || seen.isFinished || (ahead > lead(0.3) && line.output.isFull) {
            isHeld = false
            if wantsPlay {
                startClock()
                report(playing: true, buffering: false)
            }
        }
        // N103: silence with nothing said (the system's stop, a clock standing still, a feed that ended).
        let verdict = outputWatch.look(OutputWatch.Glance(
            wall: (ContinuousClock.now - wallStart) / .seconds(1),
            clock: line.output.time.seconds, rate: line.output.synchronizer.rate, plays: wantsPlay,
            isHeld: isHeld, isMeantToRun: line.output.isMeantToRun, isFeeding: line.isFeeding, isFinished: seen.isFinished
        ))
        if verdict != .fine {
            outputWentSilent(verdict)
            return
        }
        lineUpNextIfDue()
        tickCount += 1
        // Four times a second.
        if tickCount % 5 == 0, wantsPlay, !isHeld, let place = currentTime { onEvent?(.position(place)) }
    }

    /// N94: a transcode's exact length, known once it has been read to its end, replaces the listed one.
    private func refreshSettledDuration() {
        guard let current, let seconds = current.decoder.settledDuration else { return }
        let index = playedIndex
        let isNew = line.timeline.withLock { timeline -> Bool in
            guard timeline.segments.indices.contains(index), timeline.segments[index].loaded === current,
                  abs(timeline.segments[index].duration - seconds) > 0.0005 else { return false }
            timeline.segments[index].duration = seconds
            return true
        }
        if isNew { onEvent?(.duration(seconds)) }
    }

    /// The last song's last sample has sounded, with nothing lined up after it.
    private func finish() {
        let old = current
        current = nil
        pendingNext = nil
        wantsPlay = false
        clearTimeline()
        old?.bytes.close()
        nextLoaded?.bytes.close()
        nextLoaded = nil
        report(playing: false, buffering: false)
        onEvent?(.ended)
    }

    private func fail(_ trouble: PlayTrouble) {
        hasFailed = true
        wantsPlay = false
        cancelFade()
        isFadingOut = false
        line.output.hold()
        report(playing: false, buffering: false)
        onEvent?(.failed(trouble.message, isNetwork: trouble.isNetwork))
    }

    private func report(playing: Bool, buffering: Bool) {
        if playing != lastPlaying {
            lastPlaying = playing
            onEvent?(.playing(playing))
        }
        if buffering != lastBuffering {
            lastBuffering = buffering
            onEvent?(.buffering(buffering))
        }
    }

    // MARK: Volume and fades

    /// The renderer plays at the player's volume and the fades alone (N95): the volume the player sets carries the
    /// current song's ReplayGain, which is in the samples already.
    private func applyVolume() {
        let songGain = current == nil ? 1 : soundingGain
        let volume = songGain > 0 ? gain / songGain : gain
        line.output.volume = min(max(volume, 0), 1) * fadeLevel
    }

    private func cancelFade() {
        fadeTask?.cancel()
        fadeTask = nil
        pendingFadeIn = nil
    }

    /// Moves `fadeLevel` in a straight line to `target`.
    private func ramp(to target: Float, over length: TimeInterval, then finish: (@MainActor () -> Void)? = nil) {
        fadeTask?.cancel()
        let from = fadeLevel
        guard length > 0 else {
            fadeLevel = target
            applyVolume()
            finish?()
            return
        }
        let clock = ContinuousClock()
        let started = clock.now
        fadeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(20))
                guard let self, !Task.isCancelled else { return }
                let share = Float(min((clock.now - started) / .seconds(1) / length, 1))
                fadeLevel = from + (target - from) * share
                applyVolume()
                if share >= 1 {
                    fadeTask = nil
                    finish?()
                    return
                }
            }
        }
    }
}
