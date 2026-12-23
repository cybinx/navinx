import Foundation
import Testing
@testable import PlaybackKit

/// C68 (D225): a song that failed for a network reason is loaded again where it stopped once the
/// network is back, and plays; a few times at most, within a few minutes, and never once called off.
@MainActor
@Suite struct StreamRecoveryTests {
    /// Whether the network is there, as the app's `NetworkMonitor` says.
    @MainActor final class Network {
        var isUp = false
    }

    private func makeRig(_ network: Network) throws -> Rig {
        let rig = try Rig()
        rig.player.isNetworkAvailable = { network.isUp }
        rig.player.recoveryWaits = (.milliseconds(5), .milliseconds(5))
        return rig
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(60))
    }

    @Test func theDecisions() {
        var recovery = StreamRecovery()
        let start = Date(timeIntervalSince1970: 0)
        func fails(
            _ entry: UUID, at position: TimeInterval = 10, playing: Bool = true, network: Bool = true, after seconds: TimeInterval = 0
        ) -> Bool {
            recovery.failed(entry: entry, at: position, wasPlaying: playing, isNetwork: network, now: start + seconds)
        }
        func reload(_ entry: UUID, after seconds: TimeInterval = 0) -> StreamRecovery.Plan? {
            recovery.attempt(current: entry, now: start + seconds)
        }
        let entry = UUID()
        // Not the network's, or not playing: stopped, as before.
        #expect(!fails(entry, network: false))
        #expect(!fails(entry, playing: false))
        // Reloads of one place, gently, for five minutes from its first failure (N123), then it stays stopped.
        for wait in [5, 10, 20, 30, 30, 30] {
            #expect(fails(entry))
            #expect(recovery.pause(.seconds(5)) == .seconds(wait))
            #expect(reload(entry)?.position == 10)
        }
        #expect(!fails(entry, after: StreamRecovery.waitLimit))
        // Three reloads at least, however long the first took (a long tunnel).
        let tunnel = UUID()
        for index in 0..<StreamRecovery.attemptLimit {
            #expect(fails(tunnel, after: Double(index) * 290))
            #expect(reload(tunnel, after: Double(index) * 290 + 280) != nil)
        }
        #expect(!fails(tunnel, after: 900))
        // Another song has its own; 30 s played after a reload counts afresh.
        let other = UUID()
        #expect(fails(other, at: 0))
        #expect(reload(other) != nil)
        recovery.played(other, to: 29)
        #expect(fails(other, at: 29))
        #expect(reload(other) != nil)
        recovery.played(other, to: 29 + StreamRecovery.playedToForgive)
        for _ in 0..<StreamRecovery.attemptLimit {
            #expect(fails(other, at: 60))
            #expect(reload(other) != nil)
        }
        // Too late, or another song current: no reload.
        let late = UUID()
        #expect(fails(late))
        #expect(reload(late, after: StreamRecovery.waitLimit + 1) == nil)
        #expect(fails(late))
        #expect(reload(UUID()) == nil)
        #expect(!recovery.isWaiting)
    }

    @Test func aSongLostWithTheNetworkPlaysAgainWhereItStopped() async throws {
        let network = Network()
        let rig = try makeRig(network)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.send(.position(42))
        rig.engine.send(.playing(false))
        rig.engine.send(.failed("Lost", isNetwork: true))
        // It shows as the network falling behind, not stopped.
        #expect(rig.player.isPlaying && rig.player.isLoading)
        try await settle()
        #expect(rig.engine.loaded.count == 1)
        network.isUp = true
        rig.player.networkReturned()
        #expect(await eventually { rig.engine.loaded.count == 2 })
        #expect(rig.engine.loadedSongIDs == ["a", "a"] && rig.engine.loadStarts.last == 42)
        #expect(rig.engine.isPlaying && rig.player.isPlaying)
    }

    @Test func aFailureForAnotherReasonOrWithTheNetworkUpStopsOrRetries() async throws {
        let network = Network()
        network.isUp = true
        let rig = try makeRig(network)
        rig.player.playSong(song("a"))
        // Not the network's: stopped, as before.
        rig.engine.send(.failed("No"))
        #expect(!rig.player.isPlaying)
        rig.player.play()
        // The network's with a network there (the feed gave up): tried again after a moment.
        rig.engine.send(.failed("Lost", isNetwork: true))
        #expect(await eventually { rig.engine.loaded.count == 3 })
        #expect(rig.player.isPlaying)
    }

    @Test func itGivesUpAfterFiveMinutesOfReloads() async throws {
        let network = Network()
        network.isUp = true
        let rig = try makeRig(network)
        rig.player.playSong(song("a"))
        let reloads = StreamRecovery.attemptLimit + 2
        for reload in 1...reloads {
            rig.engine.send(.failed("Lost", isNetwork: true))
            #expect(await eventually { rig.engine.loaded.count == 1 + reload })
        }
        rig.clock.advance(StreamRecovery.waitLimit)
        rig.engine.send(.failed("Lost", isNetwork: true))
        #expect(!rig.player.isPlaying && !rig.player.isLoading)
        try await settle()
        #expect(rig.engine.loaded.count == 1 + reloads)
    }

    @Test func aNetworkBackTooLateLeavesItStopped() async throws {
        let network = Network()
        let rig = try makeRig(network)
        rig.player.playSong(song("a"))
        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.clock.advance(StreamRecovery.waitLimit + 1)
        network.isUp = true
        rig.player.networkReturned()
        #expect(await eventually { !rig.player.isPlaying })
        #expect(!rig.player.isLoading && rig.engine.loaded.count == 1)
    }

    @Test func pauseSkipStopAndAnotherServerCallItOff() async throws {
        let network = Network()
        let rig = try makeRig(network)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))

        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.pause()
        #expect(!rig.player.isPlaying && !rig.player.isLoading)
        rig.player.networkReturned()
        try await settle()
        #expect(rig.engine.loaded.count == 1)

        // Play after a failure loads it again, as before; then a skip while it waits.
        rig.player.play()
        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.skipNext()
        rig.player.networkReturned()
        try await settle()
        // The next song is loaded and plays (N125: handed over by the stopped engine, it was silent); "a" isn't again.
        #expect(rig.player.currentSong?.id == "b" && rig.engine.loadedSongIDs == ["a", "a", "b"])
        #expect(rig.player.isPlaying && rig.engine.isPlaying)

        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.stop()
        rig.player.networkReturned()
        try await settle()
        #expect(rig.engine.loaded.count == 3)

        rig.player.play()
        #expect(rig.engine.loadedSongIDs == ["a", "a", "b", "b"])
        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.reset()
        rig.player.networkReturned()
        try await settle()
        #expect(rig.engine.loaded.count == 4 && !rig.player.isPlaying)
    }

    // MARK: Offline mode by itself (C73)

    /// The server dropped and the app went to its downloads: the song still streaming carries on; when its
    /// stream fails it waits (neither skipped to a download nor stopped) until the server is back.
    @Test func offlineModeLeavesAStreamingSongAloneAndTheServerBackReloadsIt() async throws {
        let network = Network()
        network.isUp = true
        let rig = try makeRig(network)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.send(.position(42))
        rig.player.connectOffline(profileID: "profile")
        #expect(rig.engine.loaded.count == 1 && rig.engine.isPlaying && rig.player.isPlaying)
        rig.engine.send(.playing(false))
        rig.engine.send(.failed("Lost", isNetwork: true))
        #expect(rig.player.isPlaying && rig.player.isLoading)
        rig.player.networkReturned()
        try await settle()
        #expect(rig.engine.loaded.count == 1 && rig.player.currentSong?.id == "a" && rig.player.isLoading)
        rig.player.connect(client: try makeClient(server: rig.server), profileID: "profile", checksServerQueue: false)
        #expect(await eventually { rig.engine.loaded.count == 2 })
        #expect(rig.engine.loadedSongIDs == ["a", "a"] && rig.engine.loadStarts.last == 42)
        #expect(rig.engine.isPlaying && rig.player.isPlaying)
    }

    /// A song already waiting to be loaded again when offline mode starts goes on waiting (C68 called it
    /// off, and it stayed "playing" with nothing to play).
    @Test func aSongWaitingWhenOfflineModeStartsGoesOnWaiting() async throws {
        let network = Network()
        let rig = try makeRig(network)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.send(.failed("Lost", isNetwork: true))
        rig.player.connectOffline(profileID: "profile")
        #expect(rig.player.isPlaying && rig.player.isLoading)
        network.isUp = true
        rig.player.networkReturned()
        try await settle()
        #expect(rig.engine.loaded.count == 1 && rig.player.currentSong?.id == "a")
        rig.player.connect(client: try makeClient(server: rig.server), profileID: "profile", checksServerQueue: false)
        #expect(await eventually { rig.engine.loaded.count == 2 })
        #expect(rig.engine.loadedSongIDs == ["a", "a"] && rig.player.isPlaying)
    }
}
