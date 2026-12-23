import Foundation
import SubsonicKit
import Testing
@testable import PlaybackKit

/// N108: a downloaded song in a format that doesn't play here (D405), and the word that a song couldn't play (D406).
@MainActor
@Suite struct SongFailureTests {
    @MainActor
    private final class Told {
        var failures: [SongFailure] = []
    }

    /// The first bytes of a DSD file: enough for the system to say it doesn't know the format.
    private func dsdFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "n108-\(UUID().uuidString).dsf")
        var bytes = Data("DSD ".utf8)
        bytes.append(contentsOf: [28, 0, 0, 0, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 16))
        bytes.append(Data("fmt ".utf8))
        bytes.append(Data(count: 4096))
        try bytes.write(to: url)
        return url
    }

    private func opusFile() throws -> URL {
        try #require(Bundle.module.url(forResource: "transcode-sweep-from-0", withExtension: "opus", subdirectory: "Fixtures"))
    }

    private func song(_ id: String, _ suffix: String) -> Song {
        var song = Song(id: id, title: id)
        song.suffix = suffix
        song.duration = 200
        return song
    }

    private func listen(_ rig: Rig) -> Told {
        let told = Told()
        rig.player.onSongFailed = { told.failures.append($0) }
        return told
    }

    private func fail(_ rig: Rig, isNetwork: Bool = false) {
        rig.engine.send(.playing(false))
        rig.engine.send(.failed("No", isNetwork: isNetwork))
    }

    @Test func theEngineSaysWhichFilesPlay() throws {
        #expect(DownloadedFormat.isUnreadable(try dsdFile(), suffix: "dsf", contentType: nil))
        // N97: the engine reads Opus from a stream it asked for, not from a file.
        #expect(DownloadedFormat.isUnreadable(try opusFile(), suffix: "opus", contentType: "audio/ogg"))
        // A listing the engine reads is believed, whatever the file: the engine gives it back if it's wrong.
        #expect(!DownloadedFormat.isUnreadable(try dsdFile(), suffix: "mp3", contentType: nil))
        // The bytes win over an odd listing, and a missing file says nothing of its format.
        #expect(!DownloadedFormat.isUnreadable(try TestAudio.tone(seconds: 0.2), suffix: "ogg", contentType: nil))
        #expect(!DownloadedFormat.isUnreadable(URL(filePath: "/nowhere/a.wma"), suffix: "wma", contentType: nil))
    }

    @Test func onlineSuchASongComesFromTheServerAndOthersFromTheirFiles() throws {
        let rig = try Rig()
        let files = ["dsd": try dsdFile(), "flac": try TestAudio.tone(seconds: 0.2), "opus": try opusFile()]
        rig.player.localFile = { files[$0.id] }
        rig.player.playSong(song("opus", "opus"))
        #expect(rig.engine.loadedSources.last?.kind == .transcoded(format: "mp3", listedDuration: 200))
        rig.player.playSong(song("flac", "flac"), playlist: [song("flac", "flac"), song("dsd", "dsf")])
        #expect(rig.engine.loaded.last == files["flac"])
        // Lined up next as the transcode an undownloaded song gets.
        #expect(rig.engine.nextSource?.kind == .transcoded(format: "mp3", listedDuration: 200))
        // Offline there's only its file; back online, the server again.
        rig.player.connectOffline(profileID: "profile")
        #expect(rig.engine.next == files["dsd"])
        rig.player.connect(client: try makeClient(server: rig.server), profileID: "profile")
        #expect(rig.engine.nextSongID == "dsd")
        // Mobile Quality as for any stream.
        rig.defaults.set(true, forKey: TranscodingSettings.enabledKey)
        rig.defaults.set(128, forKey: TranscodingSettings.mobileBitRateKey)
        rig.player.isOnMobileData = { true }
        rig.player.refreshTranscoding()
        #expect(rig.engine.next?.params["maxBitRate"] == "128")
    }

    @Test func offlineItStopsAndSaysWhy() throws {
        let rig = try Rig(connects: false)
        rig.player.connectOffline(profileID: "profile")
        // Airplane Mode: no path either, and still not the network's failure.
        rig.player.isNetworkAvailable = { false }
        let file = try dsdFile()
        rig.player.localFile = { _ in file }
        let told = listen(rig)
        rig.player.playSong(song("a", "dsf"), playlist: [song("a", "dsf"), song("b", "dsf")])
        #expect(rig.engine.loaded == [file])
        fail(rig)
        #expect(told.failures == [.needsServer])
        #expect(!rig.player.isPlaying && !rig.player.isLoading && rig.player.currentSong?.id == "a")
        // The same, for a song reached by the queue moving on.
        rig.player.play()
        rig.engine.send(.advanced)
        fail(rig)
        #expect(told.failures == [.needsServer, .needsServer])
        #expect(rig.player.currentSong?.id == "b" && !rig.player.isPlaying)
    }

    @Test func aFailureIsToldOnceAndAgainForTheNextPlay() throws {
        let rig = try Rig()
        let told = listen(rig)
        rig.player.playSong(song("a", "mp3"))
        fail(rig)
        rig.engine.send(.failed("No"))
        #expect(told.failures == [.unplayable])
        rig.player.play()
        fail(rig)
        #expect(told.failures == [.unplayable, .unplayable])
    }

    @Test func theNetworksFailuresPausesAndSkipsAreNot() throws {
        let rig = try Rig()
        let told = listen(rig)
        rig.player.playSong(song("a", "mp3"), playlist: [song("a", "mp3"), song("b", "mp3")])
        fail(rig, isNetwork: true)
        rig.player.skipNext()
        #expect(rig.player.currentSong?.id == "b")
        // No path: a stream's failure is the network's, whatever the engine says.
        rig.player.isNetworkAvailable = { false }
        fail(rig)
        #expect(rig.player.isLoading)
        rig.player.isNetworkAvailable = { true }
        rig.player.playSong(song("c", "mp3"))
        rig.player.pause()
        fail(rig)
        #expect(told.failures.isEmpty)
    }

    // MARK: What plays in place of a song the engine gives back (N97)

    private func source(_ rig: Rig) throws -> SongSource { try #require(rig.engine.loadedSources.last) }

    @Test func aDownloadedFileThatCantPlayGivesWayToTheServerThenTheTranscodeThenNothing() throws {
        let rig = try Rig()
        let file = try TestAudio.tone(seconds: 0.2)
        rig.player.localFile = { _ in file }
        let id = "damaged-\(UUID().uuidString)"
        rig.player.playSong(song(id, "flac"))
        #expect(try source(rig).url == file)
        let ask = try #require(rig.engine.standIn)
        let server = try #require(ask(try source(rig), true))
        #expect(server.kind == .untouched(suffix: "flac", contentType: nil) && server.url.songID == id)
        let transcode = try #require(ask(server, true))
        #expect(transcode.kind == .transcoded(format: "mp3", listedDuration: 200))
        #expect(transcode.url.params["maxBitRate"] == "320" && transcode.url.songID == id)
        #expect(ask(transcode, true) == nil)
        // Its failure is a stream's from then on: with no network it waits (C68).
        rig.player.isNetworkAvailable = { false }
        fail(rig)
        #expect(rig.player.isLoading)
        // Played again, it goes straight to what plays.
        rig.player.isNetworkAvailable = { true }
        rig.player.playSong(song("other", "flac"))
        rig.player.playSong(song(id, "flac"))
        #expect(try source(rig).kind == .transcoded(format: "mp3", listedDuration: 200))
    }

    @Test func aNewDownloadOfADamagedSongIsTriedAgain() throws {
        let rig = try Rig()
        let file = try TestAudio.tone(seconds: 0.2)
        rig.player.localFile = { _ in file }
        rig.player.playSong(song("a", "flac"))
        _ = rig.engine.standIn?(try source(rig), true)
        rig.player.playSong(song("b", "flac"), playlist: [song("b", "flac")])
        #expect(try !source(rig).url.isFileURL)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: file.path)
        rig.player.playSong(song("a", "flac"), playlist: [song("a", "flac")])
        #expect(try source(rig).url == file)
    }

    @Test func offlineOrWithNoNetworkADamagedFileStopsAtOnceAndIsTold() throws {
        let file = try TestAudio.tone(seconds: 0.2)
        let offline = try Rig(connects: false)
        offline.player.connectOffline(profileID: "profile")
        let pathless = try Rig()
        pathless.player.isNetworkAvailable = { false }
        for rig in [offline, pathless] {
            rig.player.localFile = { _ in file }
            let told = listen(rig)
            // Twice: the second time the file is known, and still the only thing to play.
            for count in 1...2 {
                if count == 1 {
                    rig.player.playSong(song("a", "flac"), playlist: [song("a", "flac"), song("b", "flac")])
                } else {
                    rig.player.play()
                }
                #expect(try source(rig).url == file && rig.engine.loaded.count == count)
                #expect(rig.engine.standIn?(try source(rig), true) == nil)
                fail(rig)
                #expect(told.failures == Array(repeating: .unplayable, count: count))
                #expect(!rig.player.isPlaying && !rig.player.isLoading)
            }
        }
    }

    @Test func theSongLinedUpNextIsLinedUpFromTheServerAndStaysSo() throws {
        let rig = try Rig()
        let files = ["a": try TestAudio.tone(seconds: 0.2), "b": try TestAudio.tone(seconds: 0.2)]
        rig.player.localFile = { files[$0.id] }
        rig.player.playSong(song("a", "flac"), playlist: [song("a", "flac"), song("b", "flac")])
        let next = try #require(rig.engine.nextSource)
        #expect(next.url == files["b"])
        let other = try #require(rig.engine.standIn?(next, false))
        #expect(other.url.songID == "b")
        // A network change keeps the stand-in (nothing is lined up again).
        let changes = rig.engine.nextChanges
        rig.player.refreshTranscoding()
        #expect(rig.engine.nextChanges == changes)
        // Reached, it's a stream: its failure with no network waits.
        rig.engine.send(.advanced)
        rig.player.isNetworkAvailable = { false }
        fail(rig)
        #expect(rig.player.currentSong?.id == "b" && rig.player.isLoading)
    }

    @Test func theOldEnginesSettingsAreCleared() throws {
        let defaults = try #require(UserDefaults(suiteName: "n97.\(UUID().uuidString)"))
        for key in ["own_engine_enabled", "previous_engine_in_testflight", "previous_engine_testflight_build"] {
            defaults.set(true, forKey: key)
        }
        _ = try Rig(defaults: defaults)
        for key in PlayerModel.retiredEngineKeys { #expect(defaults.object(forKey: key) == nil) }
    }
}
