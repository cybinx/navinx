@preconcurrency import AVFoundation
import CoreMedia
import Synchronization

/// A song Navinx's own engine holds (N87): where it comes from, and its bytes and frame starts.
final class LoadedSong: Sendable {
    let source: SongSource
    let song: FLACSong

    init(_ source: SongSource, connections: any FeedConnections) {
        self.source = source
        song = FLACSong(bytes: SongBytes(url: source.url, connections: connections))
    }
}

/// Why a song stopped, or can't start, in the own engine.
struct PlayTrouble: Error, Sendable, Equatable {
    var message: String
    /// The network's (C68): the model loads the song again once it's back.
    var isNetwork = false
    /// Not for this engine at all (not FLAC after all, a transcoded stream, more than two channels): the
    /// system's player takes the song.
    var isUnplayable = false
    /// A head fetched ahead didn't match the server's song (N89): the song starts again without it.
    var isStaleHead = false

    init(message: String, isNetwork: Bool = false, isUnplayable: Bool = false, isStaleHead: Bool = false) {
        self.message = message
        self.isNetwork = isNetwork
        self.isUnplayable = isUnplayable
        self.isStaleHead = isStaleHead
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
    /// The feed has taken `next` at `joinTime` and is opening it.
    var isJoining = false
    var joinTime: CMTime = .zero
    /// The song lined up next couldn't be opened: it becomes the current song at `endTime`, failed.
    var failedNext: FailedNext?
}

enum SampleLineEvent: Sendable {
    /// The song is open and the feed stands at `position`.
    case placed(generation: Int, duration: TimeInterval, position: TimeInterval)
    /// Enough is enqueued: the clock may run.
    case started(generation: Int)
    case failed(generation: Int, PlayTrouble)
    /// The song lined up next isn't for this engine.
    case nextUnplayable(LoadedSong)
    /// The system threw away what was enqueued: everything from the playhead on goes in again.
    case systemFlush
}

/// The feed of Navinx's own engine: reads a song, decodes it and hands it to the renderer as small
/// buffers, joining the next song at the end. One run at a time, off the main actor; the engine starts a
/// new run for every load, seek and change of the next song, after the one before has ended.
final class SampleLine: @unchecked Sendable {
    enum Plan: Sendable {
        /// The song from `at` seconds, on an empty timeline.
        case start(LoadedSong, at: TimeInterval)
        /// The current song is all in up to this time: the song lined up next goes in from here.
        case join(at: CMTime)
    }

    let output: RendererOutput
    let timeline = Mutex(SampleTimeline())
    private let tell: @Sendable (SampleLineEvent) -> Void

    /// How far ahead of the listener the feed enqueues at most. A local route takes under a second by
    /// itself; AirPlay 2 takes all it's given, and a change of the next song must take back what's in.
    static let aheadLimit: TimeInterval = 30
    /// The clock starts once this much is enqueued.
    static let preroll: TimeInterval = 0.15

    init(usesReceiver: Bool, tell: @escaping @Sendable (SampleLineEvent) -> Void) {
        self.tell = tell
        output = RendererOutput(usesReceiver: usesReceiver) { _ in tell(.systemFlush) }
    }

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

    func run(_ plan: Plan, generation mine: Int) async {
        idleWatch.withLock {
            $0?.cancel()
            $0 = nil
        }
        do {
            switch plan {
            case .start(let loaded, let seconds):
                let info = try await loaded.song.open()
                var target = max(0, Int64((seconds * Double(info.sampleRate)).rounded()))
                if info.totalSamples > 0 { target = min(target, info.totalSamples - 1) }
                let reader = FLACReader(song: loaded.song, info: info)
                try await reader.seek(to: target)
                try Task.checkCancellation()
                let segment = SampleTimeline.Segment(
                    start: .zero, frame: target, sampleRate: info.sampleRate, duration: info.duration, loaded: loaded
                )
                let isMine = timeline.withLock { timeline -> Bool in
                    guard timeline.generation == mine else { return false }
                    timeline.segments = [segment]
                    return true
                }
                guard isMine else { return }
                tell(.placed(generation: mine, duration: info.duration, position: Double(target) / Double(info.sampleRate)))
                try await feed(reader, from: .zero, frame: target, generation: mine)
            case .join(let boundary):
                guard let reader = try await joinNext(at: boundary, generation: mine) else {
                    watchIdle()
                    return
                }
                try await feed(reader, from: boundary, frame: 0, generation: mine)
            }
        } catch is CancellationError {
        } catch {
            guard timeline.withLock({ $0.generation == mine }) else { return }
            tell(.failed(generation: mine, PlayTrouble(error)))
        }
    }

    private func feed(_ first: FLACReader, from start: CMTime, frame: Int64, generation mine: Int) async throws {
        var reader = first
        var segmentStart = start
        var segmentFrame = frame
        var through = start
        var maker = SampleBufferMaker()
        while true {
            // Not more than `aheadLimit` ahead of the listener.
            while true {
                try Task.checkCancellation()
                let state = timeline.withLock { ($0.enqueuedThrough, $0.isStarted) }
                if !state.1 || (state.0 - output.time).seconds < Self.aheadLimit { break }
                try await Task.sleep(for: .milliseconds(200))
            }
            guard let piece = try await reader.read() else {
                // This song's last sample is in. The next song's first is stamped directly after it.
                guard let joined = try await joinNext(at: through, generation: mine) else {
                    watchIdle()
                    return
                }
                reader = joined
                segmentStart = through
                segmentFrame = 0
                continue
            }
            let info = reader.info
            let scale = CMTimeScale(info.sampleRate)
            let stamp = segmentStart + CMTime(value: piece.frame - segmentFrame, timescale: scale)
            guard let buffer = maker.make(piece, sampleRate: info.sampleRate, channels: info.channels, at: stamp) else {
                throw PlayTrouble(message: "The audio couldn't be prepared")
            }
            guard timeline.withLock({ $0.generation == mine }) else { return }
            switch try await output.send(buffer) {
            case .taken: break
            case .flushed: return
            case .failed(let message): throw PlayTrouble(message: message)
            }
            through = stamp + CMTime(value: Int64(piece.count), timescale: scale)
            let isLast = info.totalSamples > 0 && piece.frame + Int64(piece.count) >= info.totalSamples
            let startsNow = timeline.withLock { timeline -> Bool? in
                guard timeline.generation == mine else { return nil }
                timeline.enqueuedThrough = through
                guard !timeline.isStarted, through.seconds >= Self.preroll || isLast else { return false }
                timeline.isStarted = true
                return true
            }
            guard let startsNow else { return }
            if startsNow { tell(.started(generation: mine)) }
        }
    }

    /// The song lined up next, open and at its first frame, on the timeline from `boundary`. Nil when
    /// there's none (the timeline ends at `boundary`) or it can't be opened.
    private func joinNext(at boundary: CMTime, generation mine: Int) async throws -> FLACReader? {
        let taken = timeline.withLock { timeline -> (isMine: Bool, next: LoadedSong?) in
            guard timeline.generation == mine else { return (false, nil) }
            if let next = timeline.next {
                timeline.isJoining = true
                timeline.joinTime = boundary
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
            let info = try await next.song.open()
            let reader = FLACReader(song: next.song, info: info)
            try await reader.seek(to: 0)
            let isJoined = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.next = nil
                timeline.isJoining = false
                timeline.segments.append(SampleTimeline.Segment(
                    start: boundary, frame: 0, sampleRate: info.sampleRate, duration: info.duration, loaded: next
                ))
                return true
            }
            guard isJoined else { throw CancellationError() }
            return reader
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let trouble = PlayTrouble(error)
            let isMine = timeline.withLock { timeline -> Bool in
                guard timeline.generation == mine, timeline.next === next else { return false }
                timeline.next = nil
                timeline.isJoining = false
                timeline.isFinished = true
                timeline.endTime = boundary
                // A song that isn't for this engine is no failure: the other engine takes it at the end.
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
