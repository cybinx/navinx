import AVFoundation
import Foundation
import Synchronization
import Testing
@testable import PlaybackKit

/// A song of `seconds` of near silence that says it's `claims` long; or one whose decoder never comes back until `free`.
private final class MadeUpSong: SongDecoder, @unchecked Sendable {
    static let rate = 44100
    let seconds: Double
    let format: SongFormat
    let isStuck: Bool
    private let freed = Mutex(false)
    init(seconds: Double, claims: Double? = nil, isStuck: Bool = false) {
        self.seconds = seconds
        self.isStuck = isStuck
        format = SongFormat(
            sampleRate: Self.rate, channels: 1, channelLayout: FLACFormat.channelLayout(1),
            frameCount: Int64((claims ?? seconds) * Double(Self.rate))
        )
    }
    func free() { freed.withLock { $0 = true } }
    func open() async throws -> SongFormat {
        // As Apple's parser: the thread is held, and nothing calls it off.
        while isStuck, !freed.withLock({ $0 }) { usleep(20000) }
        return format
    }
    func makeReader() async throws -> any SongReader { Reader(self) }

    private final class Reader: SongReader {
        let format: SongFormat
        private let end: Int64
        private var frame: Int64 = 0
        init(_ song: MadeUpSong) {
            format = song.format
            end = Int64(song.seconds * Double(MadeUpSong.rate))
        }
        func seek(to frame: Int64) async throws { self.frame = frame }
        func read() async throws -> PCMPiece? {
            guard frame < end else { return nil }
            let count = Int(min(1024, end - frame))
            defer { frame += Int64(count) }
            return PCMPiece(frame: frame, count: count, samples: [Float](repeating: 0.001, count: count))
        }
    }
}

/// The faults found in 1.1.3's test round (N125): songs that never open or hold no sound, commands at the wrong moment,
/// lost connections. macOS 26 and iOS 26 use the renderer's older calls whatever is asked for.
@MainActor
@Suite(.serialized) struct EngineFaultTests {
    private final class Log {
        var events: [AudioEngineEvent] = []
        func count(_ event: AudioEngineEvent) -> Int { events.filter { $0 == event }.count }
    }

    private func file(_ id: String) -> URL { URL(filePath: "/nowhere/\(UUID().uuidString)/\(id).flac") }

    private func makeEngine() -> (SampleEngine, Log) {
        let engine = SampleEngine()
        engine.volume = 0
        let log = Log()
        engine.onEvent = { log.events.append($0) }
        return (engine, log)
    }

    /// A player on the real engine whose "downloaded" songs are made up.
    private func makePlayer(_ made: [String: MadeUpSong]) throws -> (PlayerModel, SampleEngine, () -> Int) {
        let engine = SampleEngine()
        let files = made.mapValues { _ in file("x") }
        var opens = 0
        engine.decoderForTests = { source in
            opens += 1
            return made.first { files[$0.key] == source.url }?.value
        }
        let defaults = try #require(UserDefaults(suiteName: "EngineFaultTests-\(UUID().uuidString)"))
        defaults.set(RefillSource.off.rawValue, forKey: RefillSettings.modeKey)
        let player = PlayerModel(
            engine: engine, defaults: defaults,
            queueFile: FileManager.default.temporaryDirectory.appending(path: "EngineFaultTests-\(UUID().uuidString)/queue.json")
        )
        player.setVolume(0)
        player.localFile = { files[$0.id] }
        return (player, engine, { opens })
    }

    // MARK: A song that never opens

    @Test func nextLeavesASongThatNeverOpensBehind() async throws {
        let (engine, _) = makeEngine()
        let stuck = MadeUpSong(seconds: 5, isStuck: true)
        defer { stuck.free() }
        let bad = SongSource(url: file("stuck"))
        engine.decoderForTests = { $0 == bad ? stuck : nil }
        engine.load(bad, start: 0, next: nil)
        engine.play()
        try await Task.sleep(for: .milliseconds(300))
        engine.setNext(try TestAudio.tone(seconds: 4))
        engine.advanceToNext()
        #expect(await eventually(.seconds(6)) { engine.isSoundingNow && (engine.currentTime ?? 0) > 0.2 })
        engine.stop()
    }

    /// Lined up next it fails before long, so the song playing ends; a server that says nothing for as long is waited for.
    @Test func aSongThatNeverOpensFailsAndASlowServerDoesNot() async throws {
        let (engine, log) = makeEngine()
        let stuck = MadeUpSong(seconds: 5, isStuck: true)
        defer { stuck.free() }
        let bad = SongSource(url: file("stuck"))
        engine.decoderForTests = { $0 == bad ? stuck : nil }

        let connections = BlobConnections(queue: FeedSession.queue, blob: try Data(contentsOf: try TestAudio.tone(seconds: 3)))
        connections.chunk = 20
        connections.chunkDelay = 13
        let slow = SampleEngine(usesReceiver: true, connections: connections)
        slow.volume = 0
        let slowLog = Log()
        slow.onEvent = { slowLog.events.append($0) }
        slow.load(SongSource(url: try #require(URL(string: "https://music.example/rest/stream?id=slow"))), start: 0, next: nil)
        slow.play()

        engine.load(try TestAudio.tone(seconds: 1), start: 0, next: nil)
        engine.setNext(bad, crossfade: nil)
        engine.play()
        try await Task.sleep(for: .seconds(1))
        connections.queue.sync { connections.chunk = 1 << 20 }
        #expect(await eventually(.seconds(14)) { log.count(.ended) == 1 })
        #expect(await eventually(.seconds(10)) { slow.isSoundingNow })
        #expect(!slowLog.events.contains { if case .failed = $0 { true } else { false } })
        slow.stop()

        // Told once: the same file fails at once.
        engine.load(bad, start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(2)) { log.events.contains { if case .failed = $0 { true } else { false } } })
        engine.stop()
    }

    // MARK: Songs with next to no sound

    /// The look at the clock comes late, past a very short song's end: the player lines up the song after it then, and
    /// it's the next to play, not skipped.
    @Test func theSongAfterAVeryShortOneIsNotSkipped() async throws {
        let (player, engine, _) = try makePlayer([
            "a": MadeUpSong(seconds: 1), "x": MadeUpSong(seconds: 0.12), "c": MadeUpSong(seconds: 3), "d": MadeUpSong(seconds: 3),
        ])
        var started: [String] = []
        player.onListen = { if case .started(let song) = $0 { started.append(song.id) } }
        let list = songs("a", "x", "c", "d")
        player.playSong(list[0], playlist: list, startIndex: 0)
        #expect(await eventually(.seconds(10)) { engine.timelineTime > 0.85 })
        // The main thread is busy over the join and the short song.
        while engine.timelineTime < 1.2, engine.timelineTime > 0.5 { usleep(1000) }
        #expect(await eventually(.seconds(5)) { player.currentSong?.id == "c" && player.playbackTime > 0.8 })
        #expect(!started.contains("d"))
        player.stop()
    }

    @Test func aSongWithNoSoundFailsAndIsNotSkippedSilently() async throws {
        let (player, engine, _) = try makePlayer([
            "a": MadeUpSong(seconds: 1), "x": MadeUpSong(seconds: 0, claims: 20), "c": MadeUpSong(seconds: 3),
        ])
        var failures = 0
        player.onSongFailed = { _ in failures += 1 }
        let list = songs("a", "x", "c")
        player.playSong(list[0], playlist: list, startIndex: 0)
        #expect(await eventually(.seconds(10)) { failures == 1 })
        #expect(player.currentSong?.id == "x" && !player.isPlaying && !engine.isSoundingNow)
        player.skipNext()
        #expect(player.currentSong?.id == "c")
        player.stop()
    }

    @Test(arguments: [RepeatMode.one, .all], [0, 0.03])
    func repeatDoesNotLoopOverASongWithNoSound(mode: RepeatMode, seconds: Double) async throws {
        let (player, _, opens) = try makePlayer(["x": MadeUpSong(seconds: seconds, claims: 20)])
        player.changeRepeat(mode)
        player.playSong(song("x"), playlist: songs("x"), startIndex: 0)
        try await Task.sleep(for: .seconds(1))
        #expect(opens() <= 3)
        #expect(!player.isPlaying)
        player.stop()
    }

    /// A track of a twentieth of a second is played and passed (N127): nothing stops, nothing is told.
    @Test(arguments: [nil, 0, 1] as [Int?], [true, false])
    func aSongThatReallyIsThatShortIsPassed(listed: Int?, isGapless: Bool) async throws {
        let (player, _, _) = try makePlayer([
            "a": MadeUpSong(seconds: 1), "x": MadeUpSong(seconds: 0.05), "c": MadeUpSong(seconds: 3),
        ])
        if player.isGaplessEnabled != isGapless { player.toggleGapless() }
        var failures = 0
        var started: [String] = []
        player.onSongFailed = { _ in failures += 1 }
        player.onListen = { if case .started(let song) = $0 { started.append(song.id) } }
        let list = [song("a"), song("x", duration: listed), song("c")]
        player.playSong(list[0], playlist: list, startIndex: 0)
        #expect(await eventually(.seconds(10)) { player.currentSong?.id == "c" && player.playbackTime > 0.3 })
        #expect(failures == 0 && player.isPlaying)
        player.stop()
    }

    /// Repeat never goes round on it: it stops there, without a message.
    @Test(arguments: [RepeatMode.one, .all], [true, false])
    func repeatDoesNotLoopOverASongThatReallyIsThatShort(mode: RepeatMode, isGapless: Bool) async throws {
        let (player, _, opens) = try makePlayer(["x": MadeUpSong(seconds: 0.05)])
        if player.isGaplessEnabled != isGapless { player.toggleGapless() }
        var failures = 0
        player.onSongFailed = { _ in failures += 1 }
        player.changeRepeat(mode)
        let list = [song("x", duration: 0)]
        player.playSong(list[0], playlist: list, startIndex: 0)
        try await Task.sleep(for: .seconds(1.5))
        #expect(opens() <= 3)
        #expect(!player.isPlaying && failures == 0 && player.currentSong?.id == "x")
        player.stop()
    }

    /// A normal song whose length is unknown, or given wrong, starts over with Repeat One as ever.
    @Test(arguments: [(200, 0.05, 5), (nil, 0.05, 5), (200, 0.05, 0), (200, nil, 5), (nil, nil, 5), (0, nil, 5)] as [(Int?, Double?, Double)], [true, false])
    func repeatGoesOnForANormalSongOfUnknownLength(song listing: (listed: Int?, told: Double?, played: Double), isGapless: Bool) throws {
        let rig = try Rig()
        if rig.player.isGaplessEnabled != isGapless { rig.player.toggleGapless() }
        rig.player.changeRepeat(.one)
        let a = song("a", duration: listing.listed)
        rig.player.playSong(a, playlist: [a], startIndex: 0)
        rig.engine.startSounding()
        if let told = listing.told { rig.engine.send(.duration(told)) }
        rig.clock.advance(listing.played)
        rig.engine.send(isGapless ? .advanced : .ended)
        #expect(rig.player.isPlaying && rig.engine.isPlaying && rig.engine.stops == 0)
        #expect(isGapless ? rig.engine.nextSongID == "a" : rig.engine.loadedSongIDs == ["a", "a"])
    }

    /// A file cut down to nearly nothing says it's short itself; the server's listing says it isn't.
    @Test func aSongCutToNextToNothingIsTold() async throws {
        let (player, _, _) = try makePlayer(["x": MadeUpSong(seconds: 0.05), "c": MadeUpSong(seconds: 3)])
        var failures = 0
        player.onSongFailed = { _ in failures += 1 }
        player.playSong(song("x"), playlist: songs("x", "c"), startIndex: 0)
        #expect(await eventually(.seconds(5)) { failures == 1 })
        #expect(!player.isPlaying && player.currentSong?.id == "x")
        player.stop()
    }

    @Test(arguments: [true, false])
    func realFilesThatShortArePassed(crossfades: Bool) async throws {
        let (engine, log) = makeEngine()
        // Not FLAC: the system's encoder writes no file for less than one of its blocks.
        let short = try TestAudio.tone(seconds: 0.05, flac: false)
        engine.load(try TestAudio.tone(seconds: 2), start: 0, next: nil)
        engine.setNext(short, crossfade: crossfades ? Crossfade(length: 0.5, listedDuration: 2) : nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.count(.ended) == 1 })
        #expect(log.count(.advanced) == 1)
        #expect(!log.events.contains { if case .failed = $0 { true } else { false } })
        engine.stop()
    }

    // MARK: Play with nothing in the player (N127)

    enum Meanwhile: CaseIterable { case nothing, playAgain, pause, stop, next, previous, outputLost, pauseThenPlay, aSongThenPause }

    /// The sign-in takes its time; a command meanwhile calls the start off.
    @Test(arguments: Meanwhile.allCases) func aCommandCallsOffAStartWaitingForTheSignIn(meanwhile: Meanwhile) async throws {
        let before = try Rig()
        before.player.playSong(song("a"), playlist: songs("a", "b"))
        before.player.saveNow()
        #expect(await eventually { FileManager.default.fileExists(atPath: before.queueFile.path) })
        let rig = try Rig(defaults: before.defaults, queueFile: before.queueFile, connects: false)
        let client = try makeClient(server: rig.server)
        var isSignedIn = false, asked = 0, finished = 0
        func press() {
            rig.player.play(after: {
                asked += 1
                while !isSignedIn { try? await Task.sleep(for: .milliseconds(5)) }
                rig.player.connect(client: client, profileID: "profile", checksServerQueue: false)
                finished += 1
            })
        }
        press()
        #expect(await eventually { asked == 1 })
        switch meanwhile {
        case .nothing: break
        case .playAgain: press()
        case .pause: rig.player.pause()
        case .stop: rig.player.stop()
        case .next: rig.player.skipNext()
        case .previous: rig.player.skipPrevious()
        case .outputLost: rig.player.handleOutputLost()
        case .pauseThenPlay:
            rig.player.pause()
            press()
        case .aSongThenPause:
            rig.player.connect(client: client, profileID: "profile", checksServerQueue: false)
            rig.player.playSong(song("b"), playlist: songs("b"))
            rig.player.pause()
        }
        isSignedIn = true
        #expect(await eventually { finished == 1 })
        try await Task.sleep(for: .milliseconds(50))
        let plays = [.nothing, .playAgain, .pauseThenPlay].contains(meanwhile)
        #expect(rig.player.isPlaying == plays && rig.engine.isPlaying == plays)
        #expect(rig.player.currentSong?.id == (meanwhile == .aSongThenPause ? "b" : "a"))
        #expect(asked == 1)
    }

    /// The saved queue coming back, or another device's taking its place, during the wait doesn't lose the Play.
    @Test(arguments: [true, false]) func aQueueArrivingDuringTheSignInKeepsTheStart(isAnotherDevices: Bool) async throws {
        var before: Rig?
        if !isAnotherDevices {
            before = try Rig()
            before?.player.playSong(song("a"), playlist: songs("a", "b"))
            before?.player.saveNow()
            let file = try #require(before?.queueFile)
            #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        }
        let rig = try Rig(defaults: before?.defaults, queueFile: before?.queueFile, connects: false)
        if isAnotherDevices {
            rig.server.stubPayload("getPlayQueue", #","playQueue":{"entry":[{"id":"x","title":"X"},{"id":"y","title":"Y"}],"current":"y","position":61000,"username":"demo","changed":"2026-11-13T18:00:00Z","changedBy":"Navinx"}"#)
        }
        let client = try makeClient(server: rig.server)
        let wanted = isAnotherDevices ? "y" : "a"
        rig.player.play(after: {
            rig.player.connect(client: client, profileID: "profile", checksServerQueue: isAnotherDevices)
            #expect(await eventually { rig.player.currentSong?.id == wanted })
            #expect(rig.player.isStartWanted && !rig.player.isPlaying)
        })
        #expect(await eventually { rig.player.isPlaying })
        #expect(rig.engine.loadedSongIDs == [wanted] && rig.engine.isPlaying)
        #expect(!rig.player.isStartWanted)
    }

    // MARK: Crossfades

    @Test func pausedAScrubIntoTheOverlapKeepsTheSong() async throws {
        let (engine, log) = makeEngine()
        engine.load(try TestAudio.tone(seconds: 10), start: 0, next: nil)
        engine.setNext(try TestAudio.tone(seconds: 10, pitch: 660), crossfade: Crossfade(length: 3, listedDuration: 10))
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        engine.pause()
        engine.seek(to: 8.5)
        try await Task.sleep(for: .milliseconds(700))
        engine.setRate(1.25, preservesPitch: true)
        engine.setSongGains(current: 0.9, next: 0.9)
        #expect(log.count(.advanced) == 0)
        #expect(abs((engine.currentTime ?? 0) - 8.5) < 0.05)
        engine.seek(to: 2)
        #expect(log.count(.advanced) == 0)
        // Played from inside the overlap, the next song takes over as ever.
        engine.seek(to: 8.5)
        engine.play()
        #expect(await eventually(.seconds(10)) { log.count(.advanced) == 1 })
        engine.stop()
    }

    /// A song shorter than twice the crossfade: its own way out starts where its way in ends. Lining up the song after it
    /// doesn't take back the way in, which the feed is still mixing.
    @Test func aCrossfadeIntoAShortSongIsNotBrokenOff() async throws {
        let (engine, _) = makeEngine()
        let sent = SentSamples()
        engine.watchForTests = { sent.add($0) }
        let first = try TestAudio.tone(seconds: 6), short = try TestAudio.tone(seconds: 5, pitch: 660)
        let last = try TestAudio.tone(seconds: 6, pitch: 880)
        var isLined = false
        engine.onEvent = { [weak engine] event in
            guard event == .advanced, !isLined else { return }
            isLined = true
            engine?.setNext(last, crossfade: Crossfade(length: 2.5, listedDuration: 5))
        }
        engine.load(first, start: 0, next: nil)
        engine.setNext(short, crossfade: Crossfade(length: 2.5, listedDuration: 6))
        engine.play()
        // The first overlap is 3.5 s to 6 s on the timeline, the second 6 s to 8.5 s.
        #expect(await eventually(.seconds(20)) { engine.timelineTime > 6.5 })
        let outgoing = try TestAudio.reference(first), incoming = try TestAudio.reference(short)
        let heard = sent.samples, start = Int(3.5 * 44100), length = Int(2.5 * 44100)
        try #require(heard.count >= start + length)
        let wrong = (0..<length).filter { frame in
            let (fall, rise) = SongOverlap.levels(Double(frame) / Double(length))
            return abs(heard[start + frame] - (outgoing[start + frame] * fall + incoming[frame] * rise)) > 0.001
        }
        #expect(wrong.isEmpty, "\(wrong.count) frames of the mix are wrong, from \(wrong.first ?? 0)")
        #expect(engine.refillCount == 0)
        engine.stop()
    }

    /// What was sent, laid out by its stamps (mono, 44.1 kHz): a later buffer replaces what it takes back.
    private final class SentSamples: Sendable {
        private let all = Mutex<[Float]>([])
        func add(_ buffer: SampleLine.Sent) {
            let at = Int((buffer.stamp.seconds * 44100).rounded())
            all.withLock { all in
                if all.count > at { all.removeLast(all.count - at) }
                if all.count < at { all.append(contentsOf: repeatElement(0, count: at - all.count)) }
                all.append(contentsOf: buffer.samples)
            }
        }
        var samples: [Float] { all.withLock { $0 } }
    }

    // MARK: Lost connections

    @Test func aSongLinedUpInADeadSpotIsAskedForAgainWhenDue() async throws {
        let connections = BlobConnections(queue: FeedSession.queue, blob: try Data(contentsOf: try TestAudio.tone(seconds: 1)))
        connections.isDown = true
        let url = try #require(URL(string: "https://music.example/rest/stream?id=dead"))
        var retry = FeedRetry.standard
        retry.window = 0.3
        let loaded = LoadedSong(SongSource(url: url), connections: connections, retry: retry)
        await #expect(throws: (any Error).self) { _ = try await SongOpening.open(loaded) { _ in 0 }.frame }
        #expect(PlayTrouble(try #require(loaded.bytes.trouble)).isNetwork)
        connections.queue.sync { connections.isDown = false }
        let duration = try await SongOpening.open(loaded) { _ in 0 }.format.duration
        #expect(duration == 1)
        loaded.bytes.close()
    }

    @Test func nextFromASongWaitingForTheNetworkPlays() throws {
        let rig = try Rig()
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.send(.playing(false))
        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.skipNext()
        #expect(rig.player.currentSong?.id == "b" && rig.player.isPlaying)
        // Loaded and told to play: the engine stopped at the failure.
        #expect(rig.engine.loadedSongIDs == ["a", "b"] && rig.engine.playFades.count == 2)
    }

    @Test func aSongDownloadedWhileItStreamsGoesOnFromItsFile() throws {
        let rig = try Rig()
        var files: [String: URL] = [:]
        rig.player.localFile = { files[$0.id] }
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.send(.position(42))
        files["a"] = file("a")
        rig.engine.send(.playing(false))
        rig.engine.send(.failed("Lost", isNetwork: true))
        #expect(rig.engine.loaded.last == files["a"] && rig.engine.loadStarts.last == 42)
        #expect(rig.player.isPlaying && rig.engine.isPlaying)
        // The file's own failure stops it: no loop.
        rig.engine.send(.failed("No"))
        #expect(rig.engine.loaded.count == 2 && !rig.player.isPlaying)
    }

    @Test func aSongDownloadedWhileLinedUpIsLinedUpFromItsFile() throws {
        let rig = try Rig()
        var files: [String: URL] = [:]
        rig.player.localFile = { files[$0.id] }
        rig.player.playSong(song("a"), playlist: songs("a", "b", "c"))
        let changes = rig.engine.nextChanges
        files["c"] = file("c")
        rig.player.songDownloaded("c")
        #expect(rig.engine.nextChanges == changes)
        files["b"] = file("b")
        rig.engine.send(.position(195))
        rig.player.songDownloaded("b")
        #expect(rig.engine.nextChanges == changes)
        rig.engine.send(.position(60))
        rig.player.songDownloaded("b")
        #expect(rig.engine.next == files["b"])
    }

    // MARK: Paused

    @Test func pausedTheFeedHardlyWakes() async throws {
        let engine = SampleEngine(usesReceiver: false)
        engine.volume = 0
        engine.load(try TestAudio.tone(seconds: 40), start: 0, next: nil)
        engine.play()
        #expect(await eventually(.seconds(10)) { engine.isSoundingNow })
        engine.pause()
        try await Task.sleep(for: .seconds(1))
        let before = engine.roomWaits
        try await Task.sleep(for: .seconds(3))
        #expect(engine.roomWaits - before <= 5)
        // And it goes on as soon as there's room again.
        engine.play()
        try await Task.sleep(for: .seconds(6))
        #expect((engine.currentTime ?? 0) > 5.5)
        #expect(engine.refillCount == 0)
        engine.stop()
    }
}
