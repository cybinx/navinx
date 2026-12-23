import Foundation
import Synchronization
import Testing
@testable import PlaybackKit

/// N128: a read of `SongBytes` always ends. Whatever ends a run of tries starts another, fails the read or wakes it;
/// before, a retry window that ended while the reader was between two looks left it parked with nothing to wake it.
@Suite(.serialized) struct SongBytesWakeTests {
    /// A server whose every answer is the test's own step, on the feed's queue.
    final class StepServer: FeedConnections, @unchecked Sendable {
        private final class Sending: FeedTask {
            func cancel() {}
        }

        let queue: DispatchQueue
        let generation = 0
        // On `queue`.
        private var handlers: [any FeedTaskHandler] = []
        private var offsets: [Int] = []
        private var answered: Set<Int> = []
        private var dropped: Set<Int> = []
        private let onStart: @Sendable (StepServer, Int) -> Void

        init(queue: DispatchQueue, onStart: @escaping @Sendable (StepServer, Int) -> Void) {
            self.queue = queue
            self.onStart = onStart
        }

        var count: Int { queue.sync { handlers.count } }

        func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
            let range = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst("bytes=".count).split(separator: "-")
            handlers.append(handler)
            offsets.append(range.first.flatMap { Int($0) } ?? 0)
            let index = handlers.count - 1
            queue.async { [self] in onStart(self, index) }
            return Sending()
        }

        func renew(ifStill generation: Int) {}
        func whenRenewed(_ action: @escaping @Sendable () -> Void) {}

        // The steps, on `queue`.

        /// A part of a 1,000-byte song from where it was asked.
        func answer(_ index: Int) {
            let url = URL(string: "https://music.example/rest/stream?id=wake")!
            let headers = ["Content-Type": "audio/mpeg", "Content-Range": "bytes \(offsets[index])-999/1000"]
            _ = handlers[index].received(HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: headers)!)
            answered.insert(index)
        }

        /// The request has answered and hasn't been dropped yet.
        func isOpen(_ index: Int) -> Bool { answered.contains(index) && !dropped.contains(index) }

        func send(_ index: Int, _ count: Int) {
            handlers[index].received(Data(repeating: 7, count: count))
        }

        func drop(_ index: Int) {
            dropped.insert(index)
            handlers[index].finished(URLError(.networkConnectionLost))
        }
    }

    /// A clock the test moves.
    final class Hands: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_000_000))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    /// How a read ended, for a test that can't wait on one that never does.
    final class Outcome: Sendable {
        private let box = Mutex<Result<Int, any Error>?>(nil)
        func set(_ result: Result<Int, any Error>) { box.withLock { $0 = result } }
        var result: Result<Int, any Error>? { box.withLock { $0 } }

        func wait(_ limit: Duration) async -> Result<Int, any Error>? {
            let deadline = ContinuousClock.now + limit
            while ContinuousClock.now < deadline {
                if let result { return result }
                try? await Task.sleep(for: .milliseconds(2))
            }
            return result
        }
    }

    private func makeBytes(_ server: StepServer, _ hands: Hands, wait: TimeInterval = 0.001) -> SongBytes {
        SongBytes(
            url: URL(string: "https://music.example/rest/stream?id=wake")!, connections: server,
            retry: FeedRetry(waits: [wait], window: 30, timeout: 30), queue: server.queue, now: { hands.now }, heads: nil,
            budget: RequestBudget(burst: 100_000, interval: 0.000_1)
        )
    }

    private func reading(_ bytes: SongBytes) -> (Outcome, Task<Void, Never>) {
        let outcome = Outcome()
        let task = Task {
            do { outcome.set(.success(try await bytes.readFully(at: 0, count: 1000).count)) } catch { outcome.set(.failure(error)) }
        }
        return (outcome, task)
    }

    /// The exact order: the reader has looked (bytes on their way), the window ends with the next drop, then it parks.
    @Test func aWindowEndingJustBeforeTheReaderParksFailsTheRead() async throws {
        let queue = DispatchQueue(label: "wake.exact")
        let hands = Hands()
        let server = StepServer(queue: queue) { server, index in
            server.answer(index)
            if index == 0 { server.send(0, 100) }
        }
        let bytes = makeBytes(server, hands)
        bytes.beforeParkingForTests = {
            // What the reader asked for is looked at first (`steer`): its bytes are on their way.
            queue.sync {}
            queue.sync {
                if server.isOpen(0) {
                    // The first drop: a new try a moment later, whose answer wakes the reader.
                    server.drop(0)
                } else if server.isOpen(1) {
                    // The reader is awake and has asked again. The next drop comes after the window, before it parks.
                    hands.advance(31)
                    server.drop(1)
                }
            }
        }
        let (outcome, task) = reading(bytes)
        let result = await outcome.wait(.seconds(3))
        if result == nil {
            let progress = bytes.readerProgress
            Issue.record("""
                the read is parked for ever: \(server.count) requests and none under way, no failure \
                (\(String(describing: bytes.trouble))), reader waiting \(progress.isWaiting)
                """)
        }
        if case .failure(let error)? = result {
            #expect(PlayTrouble(error).isNetwork)
        } else if result != nil {
            Issue.record("read a song that never came")
        }
        #expect(server.count == 2)
        task.cancel()
        bytes.close()
    }

    /// The same by chance, many times: each try's answer wakes the reader and its drop follows within microseconds,
    /// the second one after the window. Every round ends as a network failure, after exactly its two requests: none
    /// parks for ever, and none gets a window of its own again while it's being read.
    /// `N128_ROUNDS`: more rounds, for a look at unfixed code.
    @Test func aWindowEndingAsTheReaderLooksAlwaysEndsTheRead() async throws {
        let rounds = ProcessInfo.processInfo.environment["N128_ROUNDS"].flatMap { Int($0) } ?? 300
        let queue = DispatchQueue(label: "wake.chance")
        var hung = 0, again = 0, failed = 0
        for round in 0..<rounds {
            let hands = Hands()
            let server = StepServer(queue: queue) { server, index in
                if index == 0 {
                    server.answer(0)
                    server.send(0, 100)
                }
                // Each later try: its answer, then the drop, after the window, as the reader looks again.
                queue.asyncAfter(deadline: .now() + .microseconds(index == 0 ? 300 : 0)) {
                    if index > 0 { server.answer(index) }
                    queue.asyncAfter(deadline: .now() + .microseconds((round * 7) % 60)) {
                        if index > 0 { hands.advance(31) }
                        server.drop(index)
                    }
                }
            }
            let bytes = makeBytes(server, hands)
            let (outcome, task) = reading(bytes)
            let result = await outcome.wait(.seconds(2))
            if result == nil {
                hung += 1
            } else if case .failure(let error)? = result, PlayTrouble(error).isNetwork {
                failed += 1
            }
            if server.count > 2 { again += 1 }
            task.cancel()
            bytes.close()
            if hung >= 5 { break }
        }
        #expect(hung == 0, "\(hung) reads parked for ever")
        #expect(again == 0, "\(again) reads got a new window while they waited")
        print("N128 wake rounds: \(rounds), failed as the network's \(failed), parked for ever \(hung), new window \(again)")
    }
}
