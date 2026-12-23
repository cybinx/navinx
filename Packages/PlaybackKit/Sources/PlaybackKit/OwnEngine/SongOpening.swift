import Foundation
import Synchronization

/// Opens a song for the feed, and gives up on one whose decoder never comes back (N125): a damaged file can hold Apple's
/// parser for ever, and nothing can stop it there. Before, Next, the end of the song playing and everything after waited
/// for it. Such an open is left behind and counts as failed.
///
/// A slow server isn't a stuck decoder: time counts only while no read waits for bytes and none is asked for
/// (`SongBytes.readerProgress`); how long a read may wait is the connection's own rule (`FeedRetry`).
enum SongOpening {
    static let tick: Duration = .milliseconds(500)
    /// Ticks in a row with nothing read and nothing waited for: 10 s. Ticks, not a clock: the app suspended doesn't count.
    static let limit = 20
    /// How long an open that's called off (Next, a seek) may take to end before it's left behind.
    static let grace: Duration = .seconds(1)

    /// Downloaded files that held their decoder: not opened again in this run of the app, since each open left behind
    /// goes on taking a processor. (A stream's next open is a transcode: `TranscodeOnlySongs`.)
    private static let stuckFiles = Mutex<Set<URL>>([])

    /// `song` open, with a reader at the frame `place` gives for its format.
    static func open(
        _ song: LoadedSong, at place: @escaping @Sendable (SongFormat) -> Int64
    ) async throws -> (format: SongFormat, reader: any SongReader, frame: Int64) {
        // A song lined up in a dead spot keeps that failure: opened when it's due, it's asked for again (N125).
        if case .network? = song.bytes.trouble { song.bytes.revive() }
        let opened = try await watched(song) {
            let format = try await song.decoder.open()
            let frame = place(format)
            let reader = try await song.decoder.makeReader()
            // Called off while the server kept it waiting, and left behind: the open after it reads the same song now.
            try Task.checkCancellation()
            try await reader.seek(to: frame)
            return Opened(format: format, reader: reader, frame: frame)
        }
        return (opened.format, opened.reader, opened.frame)
    }

    /// Handed over once, from the open to the run that asked for it.
    private struct Opened: @unchecked Sendable {
        var format: SongFormat
        var reader: any SongReader
        var frame: Int64
    }

    /// `work` on `song`'s decoder, or a failure when it's stuck. Called off, it ends at the latest after `grace`.
    static func watched<Value: Sendable>(
        _ song: LoadedSong, _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        guard !stuckFiles.withLock({ $0.contains(song.source.url) }) else { throw stuck }
        let answer = OneAnswer<Result<Value, any Error>>()
        let isDone = Flag()
        let worker = Task {
            let result: Result<Value, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            isDone.raise()
            answer.give(result)
        }
        // Goes on after a call-off, until the work ends: a stuck one is noted all the same.
        Task {
            var still = 0
            var reads = song.bytes.readerProgress.reads
            while true {
                try? await Task.sleep(for: tick)
                if isDone.isRaised { return }
                let now = song.bytes.readerProgress
                still = now.isWaiting || now.reads != reads ? 0 : still + 1
                reads = now.reads
                guard still >= limit else { continue }
                PlaybackLog.log.error("own engine: a song's decoder doesn't come back; left behind")
                if song.source.url.isFileURL {
                    stuckFiles.withLock { _ = $0.insert(song.source.url) }
                } else if case .untouched = song.source.kind {
                    TranscodeOnlySongs.shared.note(song.source.url)
                }
                answer.give(.failure(stuck))
                return
            }
        }
        return try await withTaskCancellationHandler {
            try await answer.wait().get()
        } onCancel: {
            worker.cancel()
            Task {
                try? await Task.sleep(for: grace)
                answer.give(.failure(CancellationError()))
            }
        }
    }

    private static var stuck: PlayTrouble { ToolboxSong.unplayable("its decoder doesn't come back") }

    private final class Flag: Sendable {
        private let raised = Mutex(false)
        var isRaised: Bool { raised.withLock { $0 } }
        func raise() { raised.withLock { $0 = true } }
    }
}

/// One answer for one waiter, whoever gives it first (N125).
final class OneAnswer<Value: Sendable>: Sendable {
    private enum State {
        case open
        case waiting(CheckedContinuation<Value, Never>)
        case given(Value)
        case taken
    }

    private let state = Mutex(State.open)

    func give(_ value: Value) {
        let waiter = state.withLock { state -> CheckedContinuation<Value, Never>? in
            switch state {
            case .open:
                state = .given(value)
                return nil
            case .waiting(let waiter):
                state = .taken
                return waiter
            case .given, .taken:
                return nil
            }
        }
        waiter?.resume(returning: value)
    }

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            let value = state.withLock { state -> Value? in
                if case .given(let value) = state {
                    state = .taken
                    return value
                }
                state = .waiting(continuation)
                return nil
            }
            if let value { continuation.resume(returning: value) }
        }
    }
}
