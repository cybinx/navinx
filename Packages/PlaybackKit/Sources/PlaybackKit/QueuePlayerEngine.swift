@preconcurrency import AVFoundation

/// `AudioEngine` over `AVQueuePlayer`, which is also what the Flutter app's `just_audio` uses on iOS.
/// Keeping the next song queued is what makes the change gapless.
///
/// AVFoundation's observers call back on arbitrary threads, so each one hops to the main actor and
/// reads the player's state there rather than trusting a captured value.
@MainActor
public final class QueuePlayerEngine: AudioEngine {
    public var onEvent: (@MainActor (AudioEngineEvent) -> Void)?

    /// Replaced only after a media-services reset (`resetMediaServices`).
    private var player = AVQueuePlayer()
    private var current: Tracked?
    private var next: Tracked?
    /// The song lined up next, not yet handed to the player: it waits for the current song to be fetched
    /// (C105, D284; `NextLineUp`).
    private var pendingNext: SongSource?
    /// A streamed song whose data ran out while the player says it's playing (C105, D284).
    private var starvation = StreamStarvation()
    /// The current item, once it failed for the network's sake (N80, D306): the player moving past it isn't the
    /// song ending (C68 loads it again where it stopped).
    private weak var networkFailure: AVPlayerItem?
    /// The current item, once it failed for any reason (N88): the player moving past it isn't the song ending
    /// either, so the next song doesn't start in its place (Flutter stops at a failed song).
    private weak var failedItem: AVPlayerItem?
    private let wallClock = ContinuousClock()
    private lazy var wallStart = wallClock.now
    private var observers: [NSKeyValueObservation] = []
    nonisolated(unsafe) private var timeObserver: Any?

    /// Whether `play` has been asked for and not undone.
    private var wantsPlay = false
    /// Where to seek once the item is ready: an item can't seek before that.
    private var pendingSeek: TimeInterval?
    private var isSeeking = false
    private var seekGeneration = 0
    /// What was last reported; nil after a `load`, so the first report about a new song carries both
    /// (the player sets its own loading state, which an unchanged value would leave standing).
    private var lastPlaying: Bool? = false
    private var lastBuffering: Bool? = false
    /// The pitch mode every item gets (`setRate`); the speed is the player's `defaultRate`.
    private var preservesPitch = true

    /// An item with its observers, which end with it.
    private struct Tracked {
        let item: AVPlayerItem
        /// The song it plays, and whether its asset asked for precise timing: a seek on an item without it may
        /// need a new item with it (N86, D356).
        let source: SongSource
        let isPrecise: Bool
        let observers: [NSKeyValueObservation]
        let failureObserver: any NSObjectProtocol
        let stallObserver: any NSObjectProtocol
    }

    public init() {
        observePlayer()
    }

    private func observePlayer() {
        observers = [
            player.observe(\.currentItem) { [weak self] _, _ in
                Task { @MainActor in self?.currentItemChanged() }
            },
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor in self?.statusChanged() }
            },
        ]
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated { self?.tick(seconds) }
        }
    }

    /// After a media-services reset the player is dead: a new one, with the old one's volume and speed.
    public func resetMediaServices() {
        stop()
        let volume = player.volume
        let rate = player.defaultRate
        observers.forEach { $0.invalidate() }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player = AVQueuePlayer()
        player.volume = volume
        player.defaultRate = rate
        observePlayer()
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for tracked in [current, next].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(tracked.failureObserver)
            NotificationCenter.default.removeObserver(tracked.stallObserver)
        }
    }

    public var hasItem: Bool { current != nil }

    /// What the player runs at now (0 when paused), and the current item's pitch mode: for the live tests.
    var playerRate: Float { player.rate }
    var currentPitchAlgorithm: AVAudioTimePitchAlgorithm? { current?.item.audioTimePitchAlgorithm }
    var nextPitchAlgorithm: AVAudioTimePitchAlgorithm? { next?.item.audioTimePitchAlgorithm }
    /// Whether the song lined up next has been handed to the player yet (tests).
    var hasNextItem: Bool { next != nil }
    /// Whether the current item asked for precise timing (tests, N86).
    var isCurrentPrecise: Bool? { current?.isPrecise }
    var isNextPending: Bool { pendingNext != nil }
    /// Where the player is and whether it's making sound: for the live crossfade test.
    var currentSeconds: TimeInterval { player.currentTime().seconds }

    public var currentTime: TimeInterval? {
        guard current != nil else { return nil }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? max(seconds, 0) : nil
    }
    var isSoundingNow: Bool { player.timeControlStatus == .playing }

    public var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    // MARK: Commands

    public func load(_ source: SongSource, start: TimeInterval, next nextSource: SongSource?) {
        release(next)
        release(current)
        next = nil
        current = nil
        pendingNext = nil
        starvation.reset()
        networkFailure = nil
        failedItem = nil
        lastReported = nil
        wantsPlay = false
        isSeeking = false
        seekGeneration += 1
        player.pause()
        player.removeAllItems()
        lastPlaying = nil
        lastBuffering = nil

        let tracked = makeTracked(source, start: start)
        current = tracked
        player.insert(tracked.item, after: nil)
        pendingSeek = start > 0 ? start : nil
        setNext(nextSource)
    }

    /// One player can't overlap two songs, so a `crossfade` is ignored and the change is gapless
    /// (`CrossfadeEngine` does the overlap with two of these).
    public func setNext(_ source: SongSource?, crossfade: Crossfade?) {
        // The player has moved on by itself and `currentItemChanged` hasn't run yet: `current` has
        // left its queue and `next` may be the item playing, so nothing is touched. That change's
        // `.advanced` (or `.ended`) has the player line up the right next song.
        if let current, !player.items().contains(where: { $0 === current.item }) { return }
        if let next {
            player.remove(next.item)
            release(next)
            self.next = nil
        }
        pendingNext = source
        lineUpNextIfDue()
    }

    /// Hands the song lined up next to the player once it's due (`NextLineUp`), or at once (`now`).
    private func lineUpNextIfDue(now: Bool = false) {
        guard let source = pendingNext, let current, next == nil,
              player.items().contains(where: { $0 === current.item }) else { return }
        guard now || NextLineUp.isDue(
            currentIsFile: Self.isFile(current.item),
            isFetched: Self.isFetched(current.item),
            position: currentTime,
            duration: Self.knownDuration(current.item)
        ) else { return }
        pendingNext = nil
        // The next song starts from its top.
        let tracked = makeTracked(source, start: 0)
        guard player.canInsert(tracked.item, after: current.item) else {
            release(tracked)
            return
        }
        next = tracked
        player.insert(tracked.item, after: current.item)
    }

    public func advanceToNext() {
        // Next pressed before the song lined up was handed over: it's handed over now.
        lineUpNextIfDue(now: true)
        guard next != nil else { return }
        networkFailure = nil
        failedItem = nil
        player.advanceToNextItem()
        currentItemChanged()
    }

    /// No fade here: `CrossfadeEngine` fades the volume around this.
    public func play(fadeIn: TimeInterval) {
        wantsPlay = true
        starvation.reset()
        lineUpNextIfDue()
        startIfReady()
    }

    public func pause(fadeOut: TimeInterval) {
        wantsPlay = false
        starvation.reset()
        player.pause()
    }

    public func stop() {
        networkFailure = nil
        failedItem = nil
        release(next)
        release(current)
        next = nil
        current = nil
        pendingNext = nil
        starvation.reset()
        wantsPlay = false
        pendingSeek = nil
        isSeeking = false
        seekGeneration += 1
        player.pause()
        player.removeAllItems()
        report(playing: false, buffering: false)
    }

    public func setRate(_ rate: Float, preservesPitch: Bool) {
        self.preservesPitch = preservesPitch
        let algorithm = Self.pitchAlgorithm(preservesPitch)
        current?.item.audioTimePitchAlgorithm = algorithm
        next?.item.audioTimePitchAlgorithm = algorithm
        // `play()` starts at `defaultRate`. Setting `rate` itself would start a paused player, so
        // it's only touched while playing.
        player.defaultRate = rate
        if wantsPlay, player.rate != 0 { player.rate = rate }
        starvation.reset()
    }

    public func seek(to seconds: TimeInterval) {
        guard let current else { return }
        if PreciseTiming.seekNeedsPreciseItem(current.source.timing, itemIsPrecise: current.isPrecise, target: seconds),
           current.item.status != .failed, current.item !== networkFailure, replaceCurrent(startingAt: seconds) {
            return
        }
        guard current.item.status == .readyToPlay else {
            pendingSeek = seconds
            return
        }
        perform(seekTo: seconds)
    }

    /// N86 (D356): a seek on a song that plays as its bytes arrive and can't seek exactly (a streamed FLAC started
    /// from its top). The same song goes in as a new item with precise timing, in the current one's place, landing at
    /// `seconds` once it's ready; the song lined up next stays queued after it, and the change is no song's end. The
    /// player is held silent meanwhile and plays (or stays paused) as asked; the clock holds at the target, as for any
    /// seek before an item is ready. False when the player has already moved past the item: an ordinary seek then.
    private func replaceCurrent(startingAt seconds: TimeInterval) -> Bool {
        guard let old = current, player.items().contains(where: { $0 === old.item }) else { return false }
        let tracked = makeTracked(old.source, start: seconds)
        guard player.canInsert(tracked.item, after: old.item) else {
            release(tracked)
            return false
        }
        player.pause()
        starvation.reset()
        isSeeking = false
        // A seek still in flight was for the old item.
        seekGeneration += 1
        pendingSeek = seconds
        // `current` first: the player's change of item that follows is then no song's end (`currentItemChanged`).
        current = tracked
        player.insert(tracked.item, after: old.item)
        player.remove(old.item)
        release(old)
        return true
    }

    // MARK: Items

    /// An item for `source` made to start at `start` seconds, with its observers.
    private func makeTracked(_ source: SongSource, start: TimeInterval) -> Tracked {
        let precise = PreciseTiming.isWanted(source.timing, start: start)
        return track(makeItem(source.url, precise: precise), source: source, isPrecise: precise)
    }

    private func makeItem(_ url: URL, precise: Bool) -> AVPlayerItem {
        // Precise timing is what lets MP3 and AAC files' gapless information be used, but it can have the player
        // read the whole file before the item is ready: a streamed MP3 or AAC goes without it, a streamed FLAC from
        // its top (`PreciseTiming`, N85, D354; N86, D356).
        let options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: precise]
        // A server that asks for the device's certificate: the app loads the stream and feeds it (C45).
        let asset = StreamFeeder.asset(for: url, options: options) ?? AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = Self.pitchAlgorithm(preservesPitch)
        return item
    }

    private static func isFile(_ item: AVPlayerItem) -> Bool {
        (item.asset as? AVURLAsset)?.url.isFileURL ?? false
    }

    /// Every byte of the song is in: from the app's feed, or (the player's own loading) its loaded time
    /// covering the whole song.
    private static func isFetched(_ item: AVPlayerItem) -> Bool {
        if let fed = StreamFeeder.isComplete(item.asset) { return fed }
        guard let duration = knownDuration(item) else { return false }
        return item.loadedTimeRanges.contains { value in
            let range = value.timeRangeValue
            return range.start.seconds <= 0.5 && range.end.seconds >= duration - 0.5
        }
    }

    private static func knownDuration(_ item: AVPlayerItem) -> TimeInterval? {
        let seconds = item.duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// Spectral is the music-quality time-stretch (the old default snaps the rate to a few values);
    /// varispeed lets the pitch follow the speed.
    static func pitchAlgorithm(_ preservesPitch: Bool) -> AVAudioTimePitchAlgorithm {
        preservesPitch ? .spectral : .varispeed
    }

    private func track(_ item: AVPlayerItem, source: SongSource, isPrecise: Bool) -> Tracked {
        Tracked(
            item: item,
            source: source,
            isPrecise: isPrecise,
            observers: [
                item.observe(\.status) { [weak self, weak item] _, _ in
                    Task { @MainActor in
                        if let item { self?.itemStatusChanged(item) }
                    }
                },
                item.observe(\.duration) { [weak self, weak item] _, _ in
                    Task { @MainActor in
                        if let item { self?.itemDurationChanged(item) }
                    }
                },
            ],
            failureObserver: NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                object: item,
                queue: .main
            ) { [weak self, weak item] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
                let message = error?.localizedDescription
                let isNetwork = error.map(NetworkTrouble.isNetwork) ?? false
                Task { @MainActor in
                    if let item, self?.current?.item === item {
                        self?.fail(message ?? "Playback failed", isNetwork: isNetwork || QueuePlayerEngine.failedOnNetwork(item))
                    }
                }
            },
            // C105 (D284): a stall in a stream whose load has given up won't end by itself.
            stallObserver: NotificationCenter.default.addObserver(
                forName: AVPlayerItem.playbackStalledNotification,
                object: item,
                queue: .main
            ) { [weak self, weak item] _ in
                Task { @MainActor in
                    guard let self, let item, self.current?.item === item, self.wantsPlay,
                          StreamFeeder.gaveUp(item.asset) else { return }
                    self.starved(at: self.lastReported ?? self.currentTime ?? 0)
                }
            }
        )
    }

    private func release(_ tracked: Tracked?) {
        if let tracked {
            NotificationCenter.default.removeObserver(tracked.failureObserver)
            NotificationCenter.default.removeObserver(tracked.stallObserver)
        }
    }

    // MARK: What the player reports

    private func currentItemChanged() {
        let item = player.currentItem
        guard item !== current?.item else { return }
        if let failed = current?.item, failed === networkFailure || failed === failedItem || failed.status == .failed {
            // N80 (D306): the player drops an item that failed and moves on, to the song lined up next or to
            // none. Seen on the simulator: a song whose request brought nothing for 9 s failed, the player emptied
            // its queue, and that was taken for the song's end, so the next song started and C68's reload never
            // came. For a network failure the song stays the current one: the player is emptied and stays paused,
            // and the failure (told now if its status change hasn't come yet) leaves the reload to the model.
            // N88: any other failure too (Navidrome's 200 with a JSON error for a file it can't read, -11850):
            // taken for the song's end, every song after it failed the same way and the queue ran out in seconds.
            if failed !== networkFailure, failed !== failedItem { fail(failed) }
            dropAfterNetworkFailure()
            return
        }
        if let next, item === next.item {
            release(current)
            current = next
            self.next = nil
            pendingSeek = nil
            isSeeking = false
            starvation.reset()
            // A seek still in flight was for the old song: it mustn't land on this one.
            seekGeneration += 1
            onEvent?(.advanced)
            itemDurationChanged(next.item)
            if next.item.status == .failed {
                fail(next.item)
            } else {
                // What that seek's end would have done: a player held for it starts.
                startIfReady()
            }
        } else if item == nil {
            release(current)
            current = nil
            pendingNext = nil
            wantsPlay = false
            report(playing: false, buffering: false)
            onEvent?(.ended)
        }
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item === current?.item else { return }
        switch item.status {
        case .readyToPlay:
            itemDurationChanged(item)
            lineUpNextIfDue()
            if let seconds = pendingSeek {
                pendingSeek = nil
                perform(seekTo: seconds)
            } else {
                startIfReady()
            }
        case .failed:
            fail(item)
        default:
            break
        }
    }

    private func itemDurationChanged(_ item: AVPlayerItem) {
        guard item === current?.item else { return }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 { onEvent?(.duration(seconds)) }
    }

    private func statusChanged() {
        switch player.timeControlStatus {
        case .playing:
            report(playing: true, buffering: false)
        case .waitingToPlayAtSpecifiedRate:
            report(playing: true, buffering: true)
        case .paused:
            // A paused player that was meant to be playing means the system stepped in. Before an
            // item starts (a seek still to come), paused is only what's expected.
            if wantsPlay, pendingSeek == nil, !isSeeking, current != nil, player.rate == 0,
               current?.item.status == .readyToPlay {
                wantsPlay = false
            }
            report(playing: wantsPlay, buffering: wantsPlay)
        @unknown default:
            break
        }
    }

    /// The last place reported: where a starved song's sound stopped is never later than this.
    private var lastReported: TimeInterval?

    private func tick(_ seconds: TimeInterval) {
        guard !isSeeking, pendingSeek == nil, let current, seconds.isFinite else { return }
        lineUpNextIfDue()
        if wantsPlay, !Self.isFile(current.item) {
            let wall = (wallClock.now - wallStart) / .seconds(1)
            let verdict = starvation.tick(
                wall: wall, position: seconds, rate: Double(player.rate), duration: Self.knownDuration(current.item)
            )
            if case .starved(let position) = verdict {
                starved(at: position)
                return
            }
            // While it may be running slow, the clock shown holds where the slow run began.
            if let since = starvation.slowSince {
                lastReported = since.position
                return
            }
        }
        lastReported = seconds
        onEvent?(.position(seconds))
    }

    /// The song's data ran out (C105, D284): shown where its sound stopped, and failed for the network's
    /// sake so C68's reload brings it back there. The song lined up next is never played instead.
    private func starved(at position: TimeInterval) {
        starvation.reset()
        onEvent?(.position(position))
        fail("The stream stopped", isNetwork: true)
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

    /// `item` failed: a network reason where its error, or what it wraps, is the network's, or where the
    /// app's own feed gave up on the network (C68).
    private func fail(_ item: AVPlayerItem) {
        let isNetwork = item.error.map(NetworkTrouble.isNetwork) ?? false
        fail(item.error?.localizedDescription ?? "Playback failed", isNetwork: isNetwork || Self.failedOnNetwork(item))
    }

    private static func failedOnNetwork(_ item: AVPlayerItem) -> Bool {
        StreamFeeder.failedOnNetwork(item.asset)
    }

    /// After a failure the player has moved on by itself: nothing of it plays, and nothing is told.
    private func dropAfterNetworkFailure() {
        networkFailure = nil
        failedItem = nil
        release(next)
        release(current)
        next = nil
        current = nil
        pendingNext = nil
        starvation.reset()
        wantsPlay = false
        player.pause()
        player.removeAllItems()
    }

    private func fail(_ message: String, isNetwork: Bool) {
        networkFailure = isNetwork ? current?.item : nil
        failedItem = current?.item
        wantsPlay = false
        pendingSeek = nil
        player.pause()
        report(playing: false, buffering: false)
        onEvent?(.failed(message, isNetwork: isNetwork))
    }

    // MARK: Starting and seeking

    private func startIfReady() {
        guard wantsPlay, pendingSeek == nil, !isSeeking else { return }
        player.play()
    }

    private func perform(seekTo seconds: TimeInterval) {
        isSeeking = true
        seekGeneration += 1
        let generation = seekGeneration
        let time = CMTime(seconds: seconds, preferredTimescale: 1000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, generation == self.seekGeneration else { return }
                self.isSeeking = false
                self.onEvent?(.position(seconds))
                self.startIfReady()
            }
        }
    }
}
