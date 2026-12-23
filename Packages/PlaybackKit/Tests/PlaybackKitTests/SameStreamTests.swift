import Foundation
import Testing
@testable import PlaybackKit

/// N128: a song loaded again is the same stream whatever its login salt and token, which every address gets anew, so
/// what was fetched of it is kept; another song, quality, format, server or account never is.
@MainActor
@Suite(.serialized) struct SameStreamTests {
    private func source(_ query: String, host: String = "music.example", path: String = "/rest/stream") -> SongSource {
        SongSource(url: URL(string: "https://\(host)\(path)?\(query)")!, kind: .untouched(suffix: "flac", contentType: nil))
    }

    @Test func onlyTheSaltAndTokenMayDiffer() throws {
        let one = source("u=api&t=aaaa&s=1111&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3")
        let again = source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3")
        #expect(one.isSameStream(as: again))
        #expect(one.isSameStream(as: one))
        // `==` is the address as it is.
        #expect(one != again)
        let others = [
            // Another song, quality, format; none asked for; a place in it.
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song2&maxBitRate=320&format=mp3"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=128&format=mp3"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=opus"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3&timeOffset=30"),
            // Another account, server, port, path, scheme.
            source("u=test&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3", host: "other.example"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3", host: "music.example:4533"),
            source("u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3", path: "/music/rest/stream"),
            SongSource(url: URL(string: "http://music.example/rest/stream?u=api&t=bbbb&s=2222&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3")!),
            // A password login of the same account.
            source("u=api&p=enc:00&v=1.16.1&c=Navinx&id=song1&maxBitRate=320&format=mp3"),
        ]
        for other in others {
            #expect(!one.isSameStream(as: other), "\(other.url.absoluteString)")
            #expect(!other.isSameStream(as: one), "\(other.url.absoluteString)")
        }
        // Files: only the same file.
        let file = SongSource(url: URL(fileURLWithPath: "/tmp/a.flac")), second = SongSource(url: URL(fileURLWithPath: "/tmp/b.flac"))
        #expect(file.isSameStream(as: file))
        #expect(!file.isSameStream(as: second))
        #expect(!file.isSameStream(as: one))
        #expect(!one.isSameStream(as: file))
    }

    /// The song is all here; the network goes; the player loads it again where it stood, with a new salt and token.
    @Test func aFetchedSongLoadedAgainWithANewSaltNeedsNoNetwork() async throws {
        let connections = BlobConnections(queue: FeedSession.queue, blob: try Data(contentsOf: try TestAudio.tone(seconds: 3)))
        let engine = SampleEngine(usesReceiver: true, connections: connections)
        engine.volume = 0
        engine.retryForTests = FeedRetry(waits: [0.01], window: 0.2, timeout: 5)
        var events: [AudioEngineEvent] = []
        engine.onEvent = { events.append($0) }
        engine.load(source("u=api&t=aaaa&s=1111&id=same"), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow && (engine.currentTime ?? 0) > 0.3 })
        let asked = connections.queue.sync { () -> Int in
            connections.isDown = true
            return connections.starts.count
        }
        events = []
        engine.load(source("u=api&t=bbbb&s=2222&id=same"), start: 1, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) {
            (engine.isSoundingNow && (engine.currentTime ?? 0) > 1.2) || events.contains { if case .failed = $0 { true } else { false } }
        })
        #expect(!events.contains { if case .failed = $0 { true } else { false } })
        #expect(engine.isSoundingNow)
        #expect(connections.queue.sync { connections.starts.count } == asked, "it asked the server again")
        // Another song is never taken for it: with no network it fails.
        events = []
        engine.load(source("u=api&t=bbbb&s=2222&id=other"), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(5)) { events.contains { if case .failed(_, isNetwork: true) = $0 { true } else { false } } })
        engine.stop()
    }
}
