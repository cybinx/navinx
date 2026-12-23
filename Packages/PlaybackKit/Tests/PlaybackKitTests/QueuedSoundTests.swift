import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import PlaybackKit

/// N128: a network failure where the feed reads (ahead of the listener) is told when what's queued has nearly played,
/// not at once; a network that comes back meanwhile is taken up where the feed stopped, with nothing twice or skipped.
@MainActor
@Suite(.serialized) struct QueuedSoundTests {
    /// Every buffer sent, by its place on the timeline in frames (mono, 44.1 kHz).
    private final class SentLog: Sendable {
        private let all = Mutex<[(at: Int64, samples: [Float])]>([])
        func add(_ buffer: SampleLine.Sent) {
            all.withLock { $0.append((Int64((buffer.stamp.seconds * 44100).rounded()), buffer.samples)) }
        }
        var buffers: [(at: Int64, samples: [Float])] { all.withLock { $0 } }
        /// Where what's queued ends, in seconds.
        var through: TimeInterval { all.withLock { $0.last.map { Double($0.at + Int64($0.samples.count)) / 44100 } ?? 0 } }
    }

    private final class Counter: Sendable {
        private let box = Mutex(0)
        func add() { box.withLock { $0 += 1 } }
        var count: Int { box.withLock { $0 } }
    }

    private let address = SongSource(
        url: URL(string: "https://music.example/rest/stream?u=api&t=aaaa&s=1111&id=queued")!,
        kind: .untouched(suffix: "flac", contentType: nil)
    )

    /// Its first answer is lost half-way through the song's bytes; then nothing is reached until `network` counts.
    nonisolated private static func cutServer(_ blob: Data, _ network: Counter) -> HardServer {
        HardServer(queue: FeedSession.queue) { ask in
            if ask.index == 0 {
                var answer = HardServer.ranged(blob, ask)
                answer.body = blob.subdata(in: ask.offset..<blob.count / 2)
                answer.isLost = true
                return answer
            }
            return network.count == 0 ? HardServer.Answer(isRefused: true) : HardServer.ranged(blob, ask)
        }
    }

    private func isFailed(_ event: AudioEngineEvent) -> Bool {
        if case .failed = event { true } else { false }
    }

    /// The connection is lost half-way through the song's bytes and stays lost: the song fails for the network's sake
    /// only when the sound already queued has all but played.
    @Test func aLostConnectionIsToldWhenTheQueuedSoundHasPlayed() async throws {
        let blob = try Data(contentsOf: try TestAudio.tone(seconds: 8))
        let connections = BlobConnections(queue: FeedSession.queue, blob: blob)
        connections.cuts = [blob.count / 2]
        connections.goesDownAfterCut = true
        let engine = SampleEngine(usesReceiver: true, connections: connections)
        engine.volume = 0
        engine.retryForTests = FeedRetry(waits: [0.01], window: 0.05, timeout: 5)
        let sent = SentLog(), waits = Counter()
        engine.watchForTests = { sent.add($0) }
        engine.playOutWatchForTests = { waits.add() }
        var events: [AudioEngineEvent] = []
        var queuedAtFailure: TimeInterval = 0
        engine.onEvent = { [sent] event in
            if case .failed = event { queuedAtFailure = sent.through }
            events.append(event)
        }
        engine.load(address, start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(20)) { events.contains(where: isFailed) })
        let index = try #require(events.firstIndex(where: isFailed))
        guard case .failed(_, let isNetwork) = events[index] else { return }
        #expect(isNetwork)
        let place = events[..<index].reversed().compactMap { if case .position(let seconds) = $0 { seconds } else { nil } }.first
        let left = queuedAtFailure - (place ?? 0)
        print("N128 lost connection: \(queuedAtFailure) s queued, told at \(place ?? -1) s, \(left) s unplayed; waits \(waits.count)")
        #expect(queuedAtFailure > 1)
        #expect(left < 0.3, "the clock was stopped with \(left) s of good sound still queued")
        #expect(left > -0.01)
        // The watch on silence took no part.
        #expect(engine.refillCount == 0)
        #expect(engine.outputRenewals == 0)
        engine.stop()
    }

    /// The same, and the network comes back while the queued sound plays: the song goes on from where the feed stopped.
    /// Every sample goes in once, at its place, and nothing is told.
    @Test func aNetworkThatComesBackWhileTheQueuedSoundPlaysGoesOnUnheard() async throws {
        let file = try TestAudio.tone(seconds: 4)
        let blob = try Data(contentsOf: file)
        let network = Counter()
        let server = Self.cutServer(blob, network)
        let engine = SampleEngine(usesReceiver: true, connections: server)
        engine.volume = 0
        engine.retryForTests = FeedRetry(waits: [0.01], window: 0.05, timeout: 5)
        let sent = SentLog(), waits = Counter()
        engine.watchForTests = { sent.add($0) }
        // The network is back as the wait starts.
        engine.playOutWatchForTests = {
            waits.add()
            network.add()
        }
        var events: [AudioEngineEvent] = []
        engine.onEvent = { events.append($0) }
        engine.load(address, start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(20)) { events.contains(.ended) || events.contains(where: isFailed) })
        #expect(!events.contains(where: isFailed))
        #expect(events.contains(.ended))
        #expect(waits.count >= 1)
        // Held for want of samples at most; never stopped or put in again.
        #expect(events.filter { $0 == .playing(true) }.count == 1)
        #expect(engine.refillCount == 0)
        #expect(engine.systemFlushCount == 0)
        let buffers = sent.buffers
        var next: Int64 = 0
        var heard: [Float] = []
        for buffer in buffers {
            #expect(buffer.at == next, "a buffer at \(buffer.at), after one that ended at \(next)")
            next = buffer.at + Int64(buffer.samples.count)
            heard += buffer.samples
        }
        let reference = try TestAudio.reference(file)
        #expect(heard.count == reference.count)
        let wrong = zip(heard, reference).enumerated().first { abs($0.element.0 - $0.element.1) > 0.001 }
        #expect(wrong == nil, "the first wrong sample is at \(wrong?.offset ?? -1)")
        print("N128 network back: \(buffers.count) buffers, \(heard.count) of \(reference.count) samples, waits \(waits.count), requests \(server.asks.count)")
        engine.stop()
    }
}
