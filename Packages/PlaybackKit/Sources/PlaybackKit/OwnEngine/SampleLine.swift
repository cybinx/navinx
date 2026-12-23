@preconcurrency import AVFoundation
import CoreMedia
import Synchronization

/// A song Navinx's own engine holds (N87): where it comes from, its bytes, and its decoder (N91).
final class LoadedSong: Sendable {
    let source: SongSource
    let bytes: SongBytes
    let decoder: any SongDecoder
    private let gainBox: Mutex<Float>

    /// `retry`, `decoder`: tests, in place of the ones the source gets.
    init(
        _ source: SongSource, connections: any FeedConnections, retry: FeedRetry = .standard,
        decoder other: (any SongDecoder)? = nil
    ) {
        self.source = source
        bytes = SongBytes(url: source.url, connections: connections, retry: retry)
        decoder = other ?? SongDecoders.decoder(for: source, bytes: bytes)
        gainBox = Mutex(source.gain)
    }

    /// The song's ReplayGain multiplier, baked into its samples as the feed reads them (N95): the source's,
    /// until a change of the settings (`SampleEngine.setSongGains`).
    var gain: Float {
        get { gainBox.withLock { $0 } }
        set { gainBox.withLock { $0 = newValue } }
    }
}

/// Why a song stopped, or can't start, in the own engine.
struct PlayTrouble: Error, Sendable, Equatable {
    var message: String
    /// The network's (C68): the model loads the song again once it's back.
    var isNetwork = false
    /// Not for this engine at all (a format or codec it doesn't read, fewer than 8 bits): only something else in its
    /// place plays (`AudioEngine.standIn`).
    var isUnplayable = false
    /// A head fetched ahead didn't match the server's song (N89): the song starts again without it.
    var isStaleHead = false
    /// The sound output (the renderer) failed, not the song (N90): the engine makes a new output.
    var isOutput = false

    init(
        message: String, isNetwork: Bool = false, isUnplayable: Bool = false, isStaleHead: Bool = false,
        isOutput: Bool = false
    ) {
        self.message = message
        self.isNetwork = isNetwork
        self.isUnplayable = isUnplayable
        self.isStaleHead = isStaleHead
        self.isOutput = isOutput
    }

    init(_ error: any Error) {
        switch error {
        case let trouble as PlayTrouble:
            self = trouble
        case let trouble as SongBytes.Trouble:
            switch trouble {
            case .network(let message): self.init(message: message, isNetwork: true)
            case .wholeOnly: self.init(message: "The stream isn't the file itself", isUnplayable: true)
            case .staleHead: self.init(message: "The song changed on the server", isStaleHead: true)
            case .refused(let message): self.init(message: message)
            case .file: self.init(message: "The file can't be read")
            case .closed: self.init(message: "Playback stopped")
            }
        case let trouble as FLACTrouble:
            switch trouble {
            case .unplayable(let reason): self.init(message: "Not playable here: \(reason)", isUnplayable: true)
            case .cutShort: self.init(message: "The file is cut short")
            }
        default:
            self.init(message: error.localizedDescription, isNetwork: NetworkTrouble.isNetwork(error))
        }
    }
}

/// What the own engine has put on the renderer's timeline. Songs follow each other there: the next
/// song's first sample is stamped directly after the last of the one before, which is what makes the
/// change gapless; the synchronizer's clock, mapped back through the segments, is the song's place.
struct SampleTimeline: Sendable {
    struct Segment: Sendable {
        /// Where on the timeline the song's audio starts.
        var start: CMTime
        /// The song's frame at `start` (not 0 after a seek).
        var frame: Int64
        var sampleRate: Int
        var duration: TimeInterval
        var loaded: LoadedSong
        /// N95: the song came in over the end of the one before (a crossfade), mixed with it until this time.
        var mixedUntil: CMTime?
        /// The song's own frames in that mix: its fade-in, which its own overlap at its end never reaches into.
        var fadeInFrames: Int64 = 0

        /// Where the song's `frame` is on the timeline.
        func time(ofFrame target: Int64) -> CMTime {
            start + CMTime(value: target - frame, timescale: CMTimeScale(sampleRate))
        }

        /// The song's first frame at or after `time` on the timeline.
        func frame(at time: CMTime) -> Int64 {
            frame + CMTimeConvertScale(time - start, timescale: CMTimeScale(sampleRate), method: .roundTowardPositiveInfinity).value
        }
    }

    /// N95: how the song lined up next comes in over the current one's end: `seconds` of song time (the
    /// crossfade's length × the speed), counted back from the current song's end, or its listed length when its
    /// format doesn't say.
    struct Fade: Sendable, Equatable {
        var seconds: TimeInterval
        var listedDuration: TimeInterval
    }

    struct FailedNext: Sendable {
        var loaded: LoadedSong
        var trouble: PlayTrouble
    }

    /// Counts loads, seeks and re-joins: a run of the feed writes only while it's still the one meant.
    var generation = 0
    var segments: [Segment] = []
    var enqueuedThrough: CMTime = .zero
    /// Enough is enqueued for the clock to start.
    var isStarted = false
    /// The last song's last sample is in, with nothing lined up after it: the timeline ends at `endTime`.
    var isFinished = false
    var endTime: CMTime?
    /// The song lined up next, for the feed to join at the current one's end.
    var next: LoadedSong?
    /// N95: `next` crossfades in over the current song's end (nil: joined gaplessly).
    var nextFade: Fade?
    /// The feed has taken `next` at `joinTime` and is opening it.
    var isJoining = false
    var joinTime: CMTime = .zero
    /// N95: to mix it in from `joinTime` (a crossfade): the current song's samples from there are to come.
    var joinMixes = false
    /// The song lined up next couldn't be opened: it becomes the current song at `endTime`, failed.
    var failedNext: FailedNext?
}

enum SampleLineEvent: Sendable {
    /// The song is open and the feed stands at `position`.
    case placed(generation: Int, duration: TimeInterval, position: TimeInterval)
    /// Enough is enqueued: the clock may run.
    case started(generation: Int)
    /// `song`: the one being read then, which the listener may not have reached yet (N97); nil: the one asked for.
    case failed(generation: Int, PlayTrouble, song: LoadedSong?)
    /// The song lined up next isn't for this engine.
    case nextUnplayable(LoadedSong)
    /// The system threw away what was enqueued: everything from the playhead on goes in again. `why`: how it was
    /// told, for the log (N103).
    case systemFlush(why: String)
}

/// The feed of Navinx's own engine: reads a song, decodes it and hands it to the renderer as small
/// buffers, joining the next song at the end. One run at a time, off the main actor; the engine starts a
/// new run for every load, seek and change of the next song, after the one before has ended.
///
/// N95: each song's samples go in at its own ReplayGain (`LoadedSong.gain`), and a song lined up to crossfade
/// (`SampleTimeline.nextFade`) is mixed in over the current one's last seconds (`SongOverlap`).
final class SampleLine: @unchecked Sendable {
    enum Plan: Sendable {
        /// The song from `at` seconds, on an empty timeline.
        case start(LoadedSong, at: TimeInterval)
        /// The current song is all in up to this time: the song lined up next goes in from here.
        case join(at: CMTime)
        /// N95: the current song (the timeline's last segment) goes in again from its `frame`, stamped `at`: a
        /// crossfade lined up next, or taken back, is mixed in from where its overlap starts.
        case tail(at: CMTime, frame: Int64)
    }

    /// What went to the renderer (tests): a buffer's stamp, its format and samples.
    struct Sent: Sendable {
        var stamp: CMTime
        var format: SongFormat
        var count: Int
        var samples: [Float]
    }

    let output: RendererOutput
    let timeline = Mutex(SampleTimeline())
    private let tell: @Sendable (SampleLineEvent) -> Void
    /// Tests: every buffer sent, as it's sent.
    let watch = Mutex<(@Sendable (Sent) -> Void)?>(nil)
    /// Tests (N128): called as a run starts to wait for what's queued to play (`playOut`).
    let playOutWatch = Mutex<(@Sendable () -> Void)?>(nil)

    /// How far ahead of the listener the feed enqueues at most. A local route takes under a second by
    /// itself; AirPlay 2 takes all it's given, and a change of the next song must take back what's in.
    static let aheadLimit: TimeInterval = 30
    /// The same in decoded bytes (N91): hi-res and multichannel songs stop at this, sooner than `aheadLimit`.
    static let aheadBytes = 16 << 20

    /// How many seconds of a song of `format` may be enqueued ahead: 30 s or 16 MB, whichever is less.
    static func aheadSeconds(_ format: SongFormat) -> TimeInterval {
        guard format.bytesPerSecond > 0 else { return aheadLimit }
        return min(aheadLimit, Double(aheadBytes) / Double(format.bytesPerSecond))
    }
    /// The clock starts once this much is enqueued.
    static let preroll: TimeInterval = 0.15
    /// A song read from its first frame to its end that gave less than this has failed (N125), unless that's all it says
    /// it has (N127, `checkSounded`).
    static let leastAudio: TimeInterval = 0.1
    /// The listing of a song that short: it's in whole seconds, some servers' rounded up.
    static let leastListed: TimeInterval = 1.5
    /// Frames mixed at a time during an overlap.
    static let mixChunk = 4096

    init(usesReceiver: Bool, tell: @escaping @Sendable (SampleLineEvent) -> Void) {
        self.tell = tell
        output = RendererOutput(usesReceiver: usesReceiver) { why in tell(.systemFlush(why: why)) }
    }

    /// Runs of the feed under way (N103): none, with the song unfinished, and nothing more will come.
    private let runs = Mutex(0)
    var isFeeding: Bool { runs.withLock { $0 > 0 } }

    /// With the last song's end in, iOS 27 tells of the system's flushes through the receiver: listened
    /// for apart from the run, which the next run waits on, and called off when that one starts.
    private let idleWatch = Mutex<Task<Void, Never>?>(nil)

    private func watchIdle() {
        let watch = Task.detached { [output] in await output.watchWhileIdle() }
        idleWatch.withLock {
            $0?.cancel()
            $0 = watch
        }
    }

    /// This line is replaced (a new renderer, N90, or a media-services reset): its idle watch ends with it.
    func retire() {
        idleWatch.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    /// Where the feed stands in the song it's reading: the segment's mapping, and what's in so far.
    private struct Place {
        var song: LoadedSong
        var cursor: PieceCursor
        var segmentStart: CMTime
        var segmentFrame: Int64
        var through: CMTime
        /// The song's own frames already mixed into the song before it (N95): its own overlap starts after them.
        var fadeInFrames: Int64 = 0
    }

    func run(_ plan: Plan, generation mine: Int) async {
        runs.withLock { $0 += 1 }
        defer { runs.withLock { $0 -= 1 } }
        idleWatch.withLock {
            $0?.cancel()
            $0 = nil
        }
        do {
            switch plan {
            case .start(let loaded, let seconds):
                let (format, reader, target) = try await SongOpening.open(loaded) { format in
                    let target = max(0, Int64((seconds * Double(format.sampleRate)).rounded()))
                    return format.frameCount > 0 ? min(target, format.frameCount - 1) : target
                }
                try Task.checkCancellation()
                let segment = SampleTimeline.Segment(
                    start: .zero, frame: target, sampleRate: format.sampleRate, duration: format.duration, loaded: loaded
                )
                let isMine = timeline.withLock { timeline -> Bool in
                    guard timeline.generation == mine else { return false }
                    timeline.segments = [segment]
                    return true
                }
                guard isMine else { return }
                tell(.placed(generation: mine, duration: format.duration, position: Double(target) / Double(format.sampleRate)))
                try await feed(Place(
                    song: loaded, cursor: PieceCursor(reader, at: target), segmentStart: .zero, segmentFrame: target, through: .zero
                ), generation: mine)
            case .join(let boundary):
                guard let joined = try await joinNext(at: boundary, generation: mine) else {
                    watchIdle()
                    return
                }
                try await feed(Place(
                    song: joined.song, cursor: PieceCursor(joined.reader, at: 0), segmentStart: boundary, segmentFrame: 0,
                    through: boundary
                ), generation: mine)
            case .tail(let time, let frame):
                guard let segment = timeline.withLock({ $0.generation == mine ? $0.segments.last : nil }) else { return }
                let (_, reader, _) = try await SongOpening.open(segment.loaded) { _ in frame }
                try Task.checkCancellation()
                try await feed(Place(
                    song: segment.loaded, cursor: PieceCursor(reader, at: frame), segmentStart: segment.start,
                    segmentFrame: segment.frame, through: time, fadeInFrames: segment.fadeInFrames
                ), generation: mine)
            }
        } catch is CancellationError {
        } catch {
            var error = error
            var resumesFrom = ContinuousClock.now
            // N128: a network failure is told once what's queued has played; taken up again meanwhile, the feed goes on.
            while let place = await playOut(error, generation: mine, resumesFrom: resumesFrom) {
                do {
                    try await feed(place, generation: mine)
                    return
                } catch is CancellationError {
                    return
                } catch let later {
                    error = later
                    // Opened again without the network (its bytes were here), and lost where they stop: not at once again.
                    resumesFrom = ContinuousClock.now + Self.resumePause
                }
            }
            let (isMine, last) = timeline.withLock { ($0.generation == mine, $0.segments.last?.loaded) }
            guard isMine else { return }
            let mixed = error as? OutgoingTrouble
            tell(.failed(generation: mine, PlayTrouble(mixed?.error ?? error), song: mixed?.song ?? last))
        }
    }

    /// What's queued may run this low, in wall seconds, before a network failure of the feed is told (N128).
    static let playedOut: TimeInterval = 0.2
    /// Between two tries to take the song up again while what's queued plays (each lasts the connection's own window).
    static let resumePause: Duration = .seconds(1)

    /// A song opened again while what's queued plays, handed from the try to the run.
    private final class Reopened: @unchecked Sendable {
        private let lock = NSLock()
        private var held: Result<Place, any Error>?
        func give(_ result: Result<Place, any Error>) { lock.withLock { held = result } }
        func take() -> Result<Place, any Error>? {
            lock.withLock {
                defer { held = nil }
                return held
            }
        }
    }

    /// N128: the network failed where the feed reads, which is ahead of the listener: over AirPlay 2 or buffered CarPlay
    /// by up to 30 s of good sound, of this song or the one before. It was told at once, and the clock stopped there.
    /// Now the run waits until what's queued has all but played (`playedOut`) and is told then (nil), so the failure
    /// lands on the song that is sounding by then. The wait ends at once when the run is over (called off, or another
    /// generation: a seek, a skip, another song), when the clock isn't running (paused, held for want of samples,
    /// stopped by the system) and when the output has failed. A local route is well under a second ahead, and held by
    /// the time a connection's window is over: told as before. The run counts as feeding throughout, so the watch on
    /// silence (`OutputWatch`) sees nothing in it.
    ///
    /// Meanwhile the song is opened again at the first sample not yet queued, as a change of the next song does
    /// (`Plan.tail`): with the network back in time, that's the place the feed goes on from, its next sample stamped
    /// directly after the last one in, so nothing plays twice and nothing is skipped. Not inside a crossfade or a
    /// join, and not for a transcode, whose stream asked again from a time doesn't start on an exact sample: those
    /// only wait.
    private func playOut(_ error: any Error, generation mine: Int, resumesFrom: ContinuousClock.Instant) async -> Place? {
        let mixed = error as? OutgoingTrouble
        guard PlayTrouble(mixed?.error ?? error).isNetwork,
              timeline.withLock({ $0.generation == mine && $0.isStarted }) else { return nil }
        playOutWatch.withLock { $0 }?()
        let reopened = Reopened()
        var attempt: Task<Void, Never>?
        var attemptThrough = CMTime.invalid
        var mayResume = mixed == nil
        var nextTry = resumesFrom
        defer { attempt?.cancel() }
        while !Task.isCancelled {
            let seen = timeline.withLock { timeline -> (through: CMTime, last: SampleTimeline.Segment?, isPlain: Bool)? in
                guard timeline.generation == mine, timeline.isStarted else { return nil }
                return (timeline.enqueuedThrough, timeline.segments.last, !timeline.isJoining && !timeline.isFinished)
            }
            guard let seen else { return nil }
            if let result = reopened.take() {
                attempt = nil
                switch result {
                case .success(let place):
                    if seen.through == attemptThrough { return place }
                    mayResume = false
                case .failure(let trouble):
                    // Still no network: again after a moment. Anything else: only the wait is left.
                    if PlayTrouble(trouble).isNetwork { nextTry = ContinuousClock.now + Self.resumePause } else { mayResume = false }
                }
            }
            guard output.isRunning, !output.isBroken,
                  (seen.through - output.time).seconds > Self.playedOut * Double(max(output.speed, 1)) else { return nil }
            if mayResume, attempt == nil, seen.isPlain, ContinuousClock.now >= nextTry, let segment = seen.last,
               segment.mixedUntil.map({ seen.through >= $0 }) ?? true {
                if case .transcoded = segment.loaded.source.kind {
                    mayResume = false
                } else {
                    let through = seen.through
                    let frame = segment.frame(at: through)
                    attemptThrough = through
                    attempt = Task {
                        do {
                            let (_, reader, _) = try await SongOpening.open(segment.loaded) { _ in frame }
                            reopened.give(.success(Place(
                                song: segment.loaded, cursor: PieceCursor(reader, at: frame), segmentStart: segment.start,
                                segmentFrame: segment.frame, through: through, fadeInFrames: segment.fadeInFrames
                            )))
                        } catch {
                            reopened.give(.failure(error))
                        }
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return nil
    }

    private func feed(_ start: Place, generation mine: Int) async throws {
        var place = start
        var maker = SampleBufferMaker()
        /// A crossfade that couldn't be laid out here (too short, formats that don't convert): the songs join
        /// gaplessly at the end instead.
        var declined: LoadedSong?
        while true {
            try await waitForRoom(place.cursor.format)
            // N95: a crossfade lined up next starts where the current song's last seconds begin.
            let lined = timeline.withLock { timeline -> (LoadedSong, SampleTimeline.Fade)? in
                guard timeline.generation == mine, let next = timeline.next, let fade = timeline.nextFade else { return nil }
                return (next, fade)
            }
            var limit: Int64?
            if case let (next, fade)? = lined, next !== declined, let mixStart = SongOverlap.startFrame(
                place.cursor.format, seconds: fade.seconds, listedDuration: fade.listedDuration, notBefore: place.fadeInFrames
            ) {
                if place.cursor.position >= mixStart {
                    switch try await overlap(&place, with: next, fade: fade, maker: &maker, generation: mine) {
                    case .mixed: break
                    case .declined: declined = next
                    case .notNow: break
                    }
                    continue
                }
                limit = mixStart
            }
            guard let piece = try await place.cursor.read(until: limit) else {
                if place.segmentFrame == 0 { try Self.checkSounded(place.cursor.position, of: place.cursor.format, in: place.song) }
                // This song's last sample is in. The next song's first is stamped directly after it.
                guard let joined = try await joinNext(at: place.through, generation: mine) else {
                    watchIdle()
                    return
                }
                place = Place(
                    song: joined.song, cursor: PieceCursor(joined.reader, at: 0), segmentStart: place.through, segmentFrame: 0,
                    through: place.through
                )
                continue
            }
            let format = place.cursor.format
            let stamp = place.segmentStart + CMTime(value: piece.frame - place.segmentFrame, timescale: CMTimeScale(format.sampleRate))
            var baked = piece
            SongOverlap.bake(&baked.samples, gain: place.song.gain)
            let isLast = format.frameCount > 0 && piece.frame + Int64(piece.count) >= format.frameCount
            guard try await enqueue(baked, format: format, at: stamp, isLast: isLast, maker: &maker, generation: mine) else { return }
            place.through = stamp + CMTime(value: Int64(piece.count), timescale: CMTimeScale(format.sampleRate))
        }
    }

    /// Not more than 30 s or 16 MB ahead of the listener (`aheadSeconds`).
    private func waitForRoom(_ format: SongFormat) async throws {
        let ahead = Self.aheadSeconds(format)
        while true {
            try Task.checkCancellation()
            let state = timeline.withLock { ($0.enqueuedThrough, $0.isStarted) }
            let lead = (state.0 - output.time).seconds
            if !state.1 || lead < ahead { return }
            // Paused with plenty in, there's no hurry (N125): fewer wakeups.
            try await Task.sleep(for: .milliseconds(lead > 5 && !output.isRunning ? 1000 : 200))
        }
    }

    /// A song that ended at `frame`, read from its start, without giving any sound to speak of (N125). A song that really is
    /// that short is no failure (N127): it gave something, and neither the file nor the server's listing says there's more.
    private static func checkSounded(_ frame: Int64, of format: SongFormat, in song: LoadedSong) throws {
        let least = leastAudio * Double(format.sampleRate)
        guard Double(frame) < least else { return }
        var listed = song.source.listedDuration
        if case .transcoded(_, let known?) = song.source.kind { listed = known }
        if frame > 0, Double(format.frameCount) < least, (listed ?? 0) <= leastListed, format.frameCount > 0 || listed != nil { return }
        throw ToolboxSong.unplayable("no audio in it")
    }

    /// One buffer to the renderer, and the timeline told. False when this run is over (another took over, or a
    /// flush threw it away).
    private func enqueue(
        _ piece: PCMPiece, format: SongFormat, at stamp: CMTime, isLast: Bool, maker: inout SampleBufferMaker, generation mine: Int
    ) async throws -> Bool {
        guard let buffer = maker.make(piece, format: format, at: stamp) else {
            throw PlayTrouble(message: "The audio couldn't be prepared")
        }
        guard timeline.withLock({ $0.generation == mine }) else { return false }
        switch try await output.send(buffer) {
        case .taken: break
        case .flushed:
            // The engine's own flushes come with a new generation, or with this run cancelled. Neither: the system
            // threw away what was enqueued (an interruption, a route change), and through iOS 27's receiver this
            // cancelled send is all that says so. Before N103 the run just ended here, and the song sat silent,
            // "playing", until another was loaded.
            if !Task.isCancelled, timeline.withLock({ $0.generation == mine }) {
                tell(.systemFlush(why: "a send cancelled by a flush the engine didn't make"))
            }
            return false
        case .failed(let message): throw PlayTrouble(message: message, isOutput: true)
        }
        if let watch = watch.withLock({ $0 }) {
            watch(Sent(stamp: stamp, format: format, count: piece.count, samples: piece.samples))
        }
        let through = stamp + CMTime(value: Int64(piece.count), timescale: CMTimeScale(format.sampleRate))
        let startsNow = timeline.withLock { timeline -> Bool? in
            guard timeline.generation == mine else { return nil }
            timeline.enqueuedThrough = through
            guard !timeline.isStarted, through.seconds >= Self.preroll || isLast else { return false }
            timeline.isStarted = true
            return true
        }
        guard let startsNow else { return false }
        if startsNow { tell(.started(generation: mine)) }
        return true
    }

    /// The song going out couldn't be read during the mix, when the timeline's last song is already the one coming in.
    private struct OutgoingTrouble: Error {
        var song: LoadedSong
        var error: any Error
    }

    private enum Overlapped {
        /// The incoming song is the one being read now.
        case mixed
        /// No overlap after all: the songs join at the end.
        case declined
        /// The song lined up changed, or couldn't be opened (the current one plays on to its end).
        case notNow
    }

    /// N95: the crossfade from where the feed stands (the overlap's start, or later after a seek into it) to the
    /// current song's end: the incoming song opened, the frames before a whole step of both rates in alone, then
    /// both songs mixed, each at its gain, on the curve; then the incoming song carries on in `place`.
    private func overlap(
        _ place: inout Place, with next: LoadedSong, fade: SampleTimeline.Fade, maker: inout SampleBufferMaker,
        generation mine: Int
    ) async throws -> Overlapped {
        let joinTime = place.through
        let taken = timeline.withLock { timeline -> Bool in
            guard timeline.generation == mine, timeline.next === next else { return false }
            timeline.isJoining = true
            timeline.joinTime = joinTime
            timeline.joinMixes = true
            return true
        }
        guard taken else { throw CancellationError() }
        let incoming: (format: SongFormat, reader: any SongReader)
        do {
            let (format, reader, _) = try await SongOpening.open(next) { _ in 0 }
            incoming = (format, reader)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // As at a gapless join: the current song plays on to its end; a stand-in for one this
            // engine doesn't read is lined up, one that failed takes over at the end and fails.
            let trouble = PlayTrouble(error)
            let isMine = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.next = nil
                timeline.nextFade = nil
                timeline.isJoining = false
                timeline.joinMixes = false
                if !trouble.isUnplayable { timeline.failedNext = SampleTimeline.FailedNext(loaded: next, trouble: trouble) }
                return true
            }
            guard isMine else { throw CancellationError() }
            if trouble.isUnplayable { tell(.nextUnplayable(next)) }
            return .notNow
        }
        let outgoing = place.cursor.format
        let end = SongOverlap.endFrame(outgoing, listedDuration: fade.listedDuration) ?? 0
        let nextCursor = PieceCursor(incoming.reader, at: 0)
        guard let cut = SongOverlap.cut(
            from: place.cursor.position, end: end, outgoingRate: outgoing.sampleRate, incomingRate: incoming.format.sampleRate
        ), let head = OverlapHead(nextCursor, outgoing: outgoing, frames: cut.incoming) else {
            let isMine = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.isJoining = false
                timeline.joinMixes = false
                return true
            }
            guard isMine else { throw CancellationError() }
            return .declined
        }
        // Less than one step of both rates: the outgoing song alone, as it is.
        let mixFrame = place.cursor.position + cut.lead
        while place.cursor.position < mixFrame, let piece = try await place.cursor.read(until: mixFrame) {
            let stamp = place.segmentStart + CMTime(value: piece.frame - place.segmentFrame, timescale: CMTimeScale(outgoing.sampleRate))
            var baked = piece
            SongOverlap.bake(&baked.samples, gain: place.song.gain)
            guard try await enqueue(baked, format: outgoing, at: stamp, isLast: false, maker: &maker, generation: mine) else {
                throw CancellationError()
            }
            place.through = stamp + CMTime(value: Int64(piece.count), timescale: CMTimeScale(outgoing.sampleRate))
        }
        let mixStart = place.through
        let mixEnd = mixStart + CMTime(value: cut.outgoing, timescale: CMTimeScale(outgoing.sampleRate))
        let joined = timeline.withLock { timeline -> Bool in
            guard timeline.generation == mine, timeline.next === next else { return false }
            timeline.next = nil
            timeline.nextFade = nil
            timeline.isJoining = false
            timeline.joinMixes = false
            timeline.segments.append(SampleTimeline.Segment(
                start: mixStart, frame: 0, sampleRate: incoming.format.sampleRate, duration: incoming.format.duration,
                loaded: next, mixedUntil: mixEnd, fadeInFrames: cut.incoming
            ))
            return true
        }
        guard joined else { throw CancellationError() }
        var done: Int64 = 0
        while done < cut.outgoing {
            try await waitForRoom(outgoing)
            let count = Int(min(Int64(Self.mixChunk), cut.outgoing - done))
            var mixed: [Float]
            do {
                mixed = try await place.cursor.take(count)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw OutgoingTrouble(song: place.song, error: error)
            }
            let rising = try await head.take(count)
            SongOverlap.mix(
                &mixed, rising, channels: outgoing.channels, at: done, of: cut.outgoing, gains: (place.song.gain, next.gain)
            )
            let stamp = mixStart + CMTime(value: done, timescale: CMTimeScale(outgoing.sampleRate))
            let piece = PCMPiece(frame: mixFrame + done, count: count, samples: mixed)
            guard try await enqueue(piece, format: outgoing, at: stamp, isLast: false, maker: &maker, generation: mine) else {
                throw CancellationError()
            }
            done += Int64(count)
        }
        if head.isEnded { try Self.checkSounded(head.framesRead, of: incoming.reader.format, in: next) }
        // The outgoing song's samples past the overlap (an end it didn't say exactly) are left out, as today's
        // engine stops the old player at the end of its fade.
        place = Place(
            song: next, cursor: head.remainder(), segmentStart: mixStart, segmentFrame: 0, through: mixEnd,
            fadeInFrames: cut.incoming
        )
        return .mixed
    }

    /// The song lined up next, open and at its first frame, on the timeline from `boundary`. Nil when
    /// there's none (the timeline ends at `boundary`) or it can't be opened.
    private func joinNext(at boundary: CMTime, generation mine: Int) async throws -> (song: LoadedSong, reader: any SongReader)? {
        let taken = timeline.withLock { timeline -> (isMine: Bool, next: LoadedSong?) in
            guard timeline.generation == mine else { return (false, nil) }
            if let next = timeline.next {
                timeline.isJoining = true
                timeline.joinTime = boundary
                timeline.joinMixes = false
                return (true, next)
            }
            timeline.isFinished = true
            timeline.endTime = boundary
            return (true, nil)
        }
        guard taken.isMine else { throw CancellationError() }
        guard let next = taken.next else {
            startIfNeeded(generation: mine)
            return nil
        }
        do {
            let (format, reader, _) = try await SongOpening.open(next) { _ in 0 }
            let isJoined = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.next = nil
                timeline.nextFade = nil
                timeline.isJoining = false
                timeline.segments.append(SampleTimeline.Segment(
                    start: boundary, frame: 0, sampleRate: format.sampleRate, duration: format.duration, loaded: next
                ))
                return true
            }
            guard isJoined else { throw CancellationError() }
            return (next, reader)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let trouble = PlayTrouble(error)
            let isMine = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.next = nil
                timeline.nextFade = nil
                timeline.isJoining = false
                timeline.isFinished = true
                timeline.endTime = boundary
                // A song that isn't for this engine is no failure yet: a stand-in may play (`nextUnplayable`).
                if !trouble.isUnplayable { timeline.failedNext = SampleTimeline.FailedNext(loaded: next, trouble: trouble) }
                return true
            }
            guard isMine else { throw CancellationError() }
            if trouble.isUnplayable { tell(.nextUnplayable(next)) }
            startIfNeeded(generation: mine)
            return nil
        }
    }

    /// A song shorter than the preroll starts when its end is in.
    private func startIfNeeded(generation mine: Int) {
        let startsNow = timeline.withLock { timeline -> Bool in
            guard timeline.generation == mine, !timeline.isStarted, !timeline.segments.isEmpty else { return false }
            timeline.isStarted = true
            return true
        }
        if startsNow { tell(.started(generation: mine)) }
    }
}
