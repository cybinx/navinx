@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Navinx's own playback engine (N87, stages 1 and 2): an `AudioEngine` that fetches a song's bytes
/// itself (`SongBytes`, over the app's own session for every server), decodes them itself (`FLACReader`:
/// FLAC only in this stage) and plays them through a sample-buffer renderer (`RendererOutput`), the
/// output that keeps buffered AirPlay 2 and CarPlay. It starts as the bytes arrive, seeks by byte range to
/// the exact sample, and joins the next song sample after sample (gapless).
///
/// `EngineRouter` picks, song by song, between this and today's `CrossfadeEngine`, which takes everything
/// this stage doesn't play (N89: the own engine for everyone, D367). It reports the same events as `QueuePlayerEngine`, with the same meaning.
///
/// Not here yet (the router keeps such songs on today's engine): any format but FLAC, crossfade (one
/// renderer can't overlap two songs; a later stage mixes them), speeds other than 1.
@MainActor
public final class SampleEngine: AudioEngine {
    public var onEvent: (@MainActor (AudioEngineEvent) -> Void)?
    /// A song this engine can't play after all (not FLAC inside, a transcoded stream, more than two
    /// channels): the current one, to be started at `start` seconds, or (`start` nil) the one lined up
    /// next. `EngineRouter` gives it to today's engine. Unset, the current one fails and the next one is
    /// left for the song's end.
    var onUnplayable: (@MainActor (SongSource, _ start: TimeInterval?) -> Void)?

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
    private var ticker: Task<Void, Never>?
    private var tickCount = 0
    private var lastPlaying: Bool? = false
    private var lastBuffering: Bool? = false

    private var gain: Float = 1
    private var fadeLevel: Float = 1
    private var fadeTask: Task<Void, Never>?
    private var pendingFadeIn: TimeInterval?
    private var isFadingOut = false

    /// The clock is held when less than this is enqueued ahead of it, and runs again at `resumeLead`.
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
        run?.cancel()
        line.output.hold()
        line.output.flush()
        current?.song.bytes.close()
        nextLoaded?.song.bytes.close()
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
    var isNextPending: Bool { pendingNext != nil }
    var isUsingReceiver: Bool { line.output.usesReceiver }
    /// How often the system threw away what was enqueued and it went in again (tests, the live check).
    private(set) var systemFlushCount = 0
    /// Each request the current song's bytes took, by its first byte (the live check).
    var currentRequests: [Int64] { current?.song.bytes.requests ?? [] }
    /// How many of the current song's bytes came from a head fetched ahead (N89; the live check).
    var currentHeadLength: Int64 { current?.song.bytes.headLength ?? 0 }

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
        if let old, old.source == source, Self.isReusable(old) {
            // The same song again (C68's reload, a media-services reset): its bytes are kept.
            old.song.bytes.revive()
            loaded = old
        } else if let oldNext, oldNext.source == source, Self.isReusable(oldNext) {
            loaded = oldNext
        } else {
            loaded = LoadedSong(source, connections: connections)
        }
        if let old, old !== loaded { old.song.bytes.close() }
        if let oldNext, oldNext !== loaded { oldNext.song.bytes.close() }
        current = loaded
        wantsPlay = false
        hasFailed = false
        lastPlaying = nil
        lastBuffering = nil
        begin(loaded, at: max(start, 0))
        setNext(nextSource, crossfade: nil)
    }

    /// One renderer can't overlap two songs in this stage, so a `crossfade` is ignored and the change is
    /// gapless; `EngineRouter` keeps a song lined up to crossfade off this engine.
    public func setNext(_ source: SongSource?, crossfade: Crossfade?) {
        settle()
        guard current != nil else { return }
        if let source, source == nextLoaded?.source || (nextLoaded == nil && source == pendingNext) { return }
        if let old = nextLoaded {
            nextLoaded = nil
            replaceNext(with: nil)
            old.song.bytes.close()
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
        current = next
        hasFailed = false
        if old !== next { old.song.bytes.close() }
        begin(next, at: 0)
        onEvent?(.advanced)
    }

    public func play(fadeIn: TimeInterval) {
        guard current != nil, !hasFailed else { return }
        wantsPlay = true
        cancelFade()
        isFadingOut = false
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
        let isStarted = line.timeline.withLock { $0.isStarted }
        if isStarted, !isHeld { startClock() }
        report(playing: true, buffering: !isStarted || isHeld)
        startTicker()
        lineUpNextIfDue()
    }

    public func pause(fadeOut: TimeInterval) {
        wantsPlay = false
        cancelFade()
        guard fadeOut > 0, isSoundingNow, fadeLevel > 0 else {
            isFadingOut = false
            line.output.hold()
            report(playing: false, buffering: false)
            return
        }
        // The player shows paused at once; the sound follows.
        isFadingOut = true
        report(playing: false, buffering: false)
        ramp(to: 0, over: fadeOut * Double(fadeLevel)) { [weak self] in
            guard let self else { return }
            isFadingOut = false
            if !wantsPlay { line.output.hold() }
        }
    }

    public func stop() {
        cancelFade()
        isFadingOut = false
        fadeLevel = 1
        applyVolume()
        wantsPlay = false
        hasFailed = false
        pendingNext = nil
        clearTimeline()
        current?.song.bytes.close()
        nextLoaded?.song.bytes.close()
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

    /// This stage plays at normal speed only: `EngineRouter` moves a song to today's engine when another
    /// speed is asked for.
    public func setRate(_ rate: Float, preservesPitch: Bool) {}

    /// After a media-services reset the renderer is dead: a new one, with the old one's volume.
    public func resetMediaServices() {
        stop()
        line = SampleLine(usesReceiver: usesReceiver) { [eventsEnd] in eventsEnd.yield($0) }
        applyVolume()
    }

    // MARK: The feed

    private static func isReusable(_ loaded: LoadedSong) -> Bool {
        switch loaded.song.bytes.trouble {
        case nil, .network: true
        default: false
        }
    }

    /// Empties the timeline and stops the clock; the run under way ends.
    @discardableResult
    private func clearTimeline() -> (generation: Int, old: Task<Void, Never>?) {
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
        heldPosition = seconds
        let (mine, old) = clearTimeline()
        // The song lined up next stays lined up through a seek, or a flush of the system's.
        if let next = nextLoaded, next !== loaded { line.timeline.withLock { $0.next = next } }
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
        let bytes = current.song.bytes
        guard now || NextLineUp.isDue(
            currentIsFile: bytes.isFile, isFetched: bytes.isHere(from: 0), position: currentTime, duration: knownDuration
        ) else { return }
        pendingNext = nil
        let loaded = LoadedSong(source, connections: connections)
        nextLoaded = loaded
        loaded.song.bytes.warmUp()
        // Found out early, a song that isn't for this engine goes to the other one in time.
        Task.detached { [eventsEnd] in
            do {
                _ = try await loaded.song.open()
            } catch {
                if PlayTrouble(error).isUnplayable { eventsEnd.yield(.nextUnplayable(loaded)) }
            }
        }
        replaceNext(with: loaded)
    }

    private var knownDuration: TimeInterval? {
        let index = playedIndex
        let seconds = line.timeline.withLock { $0.segments.indices.contains(index) ? $0.segments[index].duration : 0 }
        return seconds > 0 ? seconds : nil
    }

    /// Tells the feed which song comes next. Before the feed has reached the current song's end, that's
    /// only a note; once the old next song's samples are in (on AirPlay 2 long before they sound), they
    /// are taken back from the join on and the new one goes in there.
    private func replaceNext(with next: LoadedSong?) {
        enum Standing {
            case noted
            case rejoin(at: CMTime, flushes: Bool)
        }
        let index = playedIndex
        let standing: Standing = line.timeline.withLock { timeline in
            if timeline.segments.count > index + 1 {
                return .rejoin(at: timeline.segments[index + 1].start, flushes: true)
            }
            if timeline.isJoining { return .rejoin(at: timeline.joinTime, flushes: false) }
            if timeline.isFinished, let end = timeline.endTime, next != nil || timeline.failedNext != nil {
                return .rejoin(at: end, flushes: false)
            }
            timeline.next = next
            return .noted
        }
        guard case .rejoin(let boundary, let flushes) = standing else { return }
        generation += 1
        let mine = generation
        line.timeline.withLock { timeline in
            timeline.generation = mine
            timeline.next = next
            timeline.isFinished = false
            timeline.endTime = nil
            timeline.failedNext = nil
            timeline.isJoining = false
            if timeline.segments.count > index + 1 { timeline.segments.removeSubrange((index + 1)...) }
            timeline.enqueuedThrough = min(timeline.enqueuedThrough, boundary)
        }
        let old = run
        old?.cancel()
        run = Task.detached { [line, eventsEnd] in
            await old?.value
            if flushes, !(await line.output.flush(from: boundary)) {
                // Too near the playhead to take back: everything goes in again from where the song is.
                eventsEnd.yield(.systemFlush)
                return
            }
            await line.run(.join(at: boundary), generation: mine)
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
            guard mine == generation, current != nil else { return }
            if wantsPlay {
                startClock()
                report(playing: true, buffering: false)
            }
        case .failed(let mine, let trouble):
            guard mine == generation, let current else { return }
            if trouble.isStaleHead {
                startAgainWithoutStaleHeads()
                return
            }
            if trouble.isUnplayable, let onUnplayable {
                onUnplayable(current.source, currentTime ?? heldPosition)
                return
            }
            if let place = currentTime { onEvent?(.position(place)) }
            fail(trouble)
        case .nextUnplayable(let loaded):
            guard loaded === nextLoaded else { return }
            nextLoaded = nil
            replaceNext(with: nil)
            loaded.song.bytes.close()
            onUnplayable?(loaded.source, nil)
        case .systemFlush:
            // Several in a row (a route change sends more than one) are one.
            guard !isFlushPending, current != nil, !hasFailed else { return }
            isFlushPending = true
            systemFlushCount += 1
            Task { [weak self] in
                guard let self, isFlushPending, let current, !hasFailed else { return }
                isFlushPending = false
                settle()
                begin(current, at: currentTime ?? heldPosition)
            }
        }
    }

    /// N89: a head fetched ahead turned out to be of another file than the server's (it's thrown away): the
    /// song it belonged to gets fresh bytes from the server. The current song starts again from its top; a song
    /// lined up next is lined up again, and the current one goes on from where it is.
    private func startAgainWithoutStaleHeads() {
        settle()
        guard let current else { return }
        if let next = nextLoaded, next.song.bytes.trouble == .staleHead {
            let fresh = LoadedSong(next.source, connections: connections)
            nextLoaded = fresh
            next.song.bytes.close()
            fresh.song.bytes.warmUp()
        }
        if current.song.bytes.trouble == .staleHead {
            let fresh = LoadedSong(current.source, connections: connections)
            current.song.bytes.close()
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
        let seen = glance()
        guard seen.isStarted, !seen.segments.isEmpty else { return true }
        let now = line.output.time
        while playedIndex + 1 < seen.segments.count, seen.segments[playedIndex + 1].start <= now {
            playedIndex += 1
            adopt(seen.segments[playedIndex].loaded)
            let duration = seen.segments[playedIndex].duration
            if duration > 0 { onEvent?(.duration(duration)) }
        }
        guard seen.isFinished, let end = seen.endTime, now >= end else { return true }
        if let failed = seen.failedNext {
            // As the system's player does: the song lined up next takes over, and fails.
            adopt(failed.loaded)
            clearTimeline()
            fail(failed.trouble)
        } else {
            finish()
        }
        return false
    }

    /// `loaded`, lined up until now, is the current song.
    private func adopt(_ loaded: LoadedSong) {
        let old = current
        current = loaded
        if nextLoaded === loaded { nextLoaded = nil }
        if let old, old !== loaded { old.song.bytes.close() }
        onEvent?(.advanced)
    }

    private func tick() {
        guard current != nil, !hasFailed else { return }
        guard advanceIfDue() else { return }
        let seen = glance()
        guard seen.isStarted, !seen.segments.isEmpty else { return }
        let ahead = (seen.through - line.output.time).seconds
        if wantsPlay, !isHeld, !seen.isFinished, ahead < Self.stallLead {
            // Running dry: the clock holds where the samples stop.
            isHeld = true
            line.output.hold()
            report(playing: true, buffering: true)
        } else if isHeld, ahead >= Self.resumeLead || seen.isFinished || (ahead > 0.3 && line.output.isFull) {
            isHeld = false
            if wantsPlay {
                startClock()
                report(playing: true, buffering: false)
            }
        }
        lineUpNextIfDue()
        tickCount += 1
        // Four times a second, as the system's player's engine tells it.
        if tickCount % 5 == 0, wantsPlay, !isHeld, let place = currentTime { onEvent?(.position(place)) }
    }

    /// The last song's last sample has sounded, with nothing lined up after it.
    private func finish() {
        let old = current
        current = nil
        pendingNext = nil
        wantsPlay = false
        clearTimeline()
        old?.song.bytes.close()
        nextLoaded?.song.bytes.close()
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

    private func applyVolume() {
        line.output.volume = gain * fadeLevel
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
