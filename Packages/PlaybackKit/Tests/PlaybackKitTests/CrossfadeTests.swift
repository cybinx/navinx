import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// When `PlayerModel` crossfades and fades, through a fake engine (C19, D88).
@MainActor
@Suite struct CrossfadePolicyTests {
    private func rig(crossfade seconds: Int = 6) throws -> Rig {
        let rig = try Rig()
        rig.defaults.set(seconds, forKey: CrossfadeSettings.secondsKey)
        return rig
    }

    @Test func offIsGapless() throws {
        let rig = try rig(crossfade: 0)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        #expect(rig.engine.nextSongID == "b" && rig.engine.crossfade == nil)
    }

    @Test func onTheNextSongOverlaps() throws {
        let rig = try rig()
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        #expect(rig.engine.nextSongID == "b")
        #expect(rig.engine.crossfade == Crossfade(length: 6, listedDuration: 200))
        // Even with gapless off: they're separate settings.
        rig.player.toggleGapless()
        #expect(rig.engine.nextSongID == "b" && rig.engine.crossfade != nil)
    }

    @Test func aSettingChangeReachesTheNextChange() throws {
        let rig = try rig(crossfade: 0)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.defaults.set(4, forKey: CrossfadeSettings.secondsKey)
        rig.player.refreshCrossfade()
        #expect(rig.engine.crossfade?.length == 4)
    }

    @Test func repeatOneWhenSongEndsAndTheQueuesEndDont() throws {
        let rig = try rig()
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.player.changeRepeat(.one)
        #expect(rig.engine.nextSongID == "a" && rig.engine.crossfade == nil)
        rig.player.changeRepeat(.off)
        rig.player.armSleepTimer(.whenSongEnds)
        #expect(rig.engine.next == nil)
        rig.player.armSleepTimer(.off)
        rig.player.skipNext()
        #expect(rig.player.currentSong?.id == "b" && rig.engine.next == nil)
    }

    @Test func theNextTrackOfTheSameAlbumStaysGapless() throws {
        let rig = try rig()
        func track(_ id: String, _ number: Int, disc: Int? = nil, album: String = "al") -> Song {
            Song(id: id, title: id, albumID: album, track: number, discNumber: disc, duration: 200)
        }
        rig.player.playSong(track("a", 1), playlist: [track("a", 1), track("b", 2), track("c", 4), track("d", 5, album: "other")])
        #expect(rig.engine.nextSongID == "b" && rig.engine.crossfade == nil)
        #expect(PlayerModel.continuesAlbum(track("x", 9, disc: 1), with: track("y", 1, disc: 2)))
        #expect(!PlayerModel.continuesAlbum(track("x", 2), with: track("y", 4)))
        #expect(!PlayerModel.continuesAlbum(track("x", 2), with: track("y", 3, album: "other")))
        rig.player.skipNext()
        // Track 2 to track 4: something was skipped, so it crossfades.
        #expect(rig.engine.nextSongID == "c" && rig.engine.crossfade != nil)
    }

    @Test func aShortSongCapsIt() throws {
        let rig = try rig(crossfade: 12)
        rig.player.playSong(song("a", duration: 8), playlist: [song("a", duration: 8), song("b", duration: 300)])
        #expect(rig.engine.crossfade?.length == 4)
        rig.player.changeSpeed(2)
        #expect(rig.engine.crossfade?.length == 2)
    }

    @Test func nextNeverCrossfades() throws {
        let rig = try rig()
        rig.player.playSong(song("a"), playlist: songs("a", "b", "c"))
        rig.player.skipNext()
        #expect(rig.engine.advances == 0)
        #expect(rig.engine.loadedSongIDs == ["a", "b"])
        #expect(rig.engine.nextSongID == "c" && rig.engine.crossfade != nil)
    }

    @Test func anOverlapMovesTheQueueOnOnce() throws {
        let rig = try rig()
        rig.player.playSong(song("a"), playlist: songs("a", "b", "c"))
        rig.engine.startSounding()
        rig.engine.send(.advanced)
        #expect(rig.player.currentSong?.id == "b" && rig.player.position == 0)
        #expect(rig.engine.nextSongID == "c" && rig.engine.crossfade != nil)
        #expect(rig.engine.loaded.count == 1)
    }

    @Test func playAndPauseFadeWhenItsOn() throws {
        let rig = try rig(crossfade: 0)
        rig.defaults.set(true, forKey: FadeSettings.enabledKey)
        rig.defaults.set(450, forKey: FadeSettings.durationKey)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        // A song started from a list doesn't fade in.
        #expect(rig.engine.playFades == [0])
        rig.player.pause()
        #expect(!rig.player.isPlaying && rig.engine.pauseFades == [0.45])
        rig.player.play()
        #expect(rig.engine.playFades == [0, 0.45])
        // Next (here a gapless hand-over) doesn't fade either.
        rig.player.skipNext()
        #expect(rig.engine.playFades == [0, 0.45])
    }

    @Test func interruptionsAndHeadphonesNeverFade() throws {
        let rig = try rig(crossfade: 0)
        rig.defaults.set(true, forKey: FadeSettings.enabledKey)
        rig.player.playSong(song("a"), playlist: songs("a", "b"))
        rig.engine.startSounding()
        rig.player.handleInterruptionBegan()
        rig.player.handleInterruptionEnded(shouldResume: true)
        #expect(rig.engine.pauseFades == [0] && rig.engine.playFades == [0, 0])
        rig.player.handleOutputLost()
        #expect(rig.engine.pauseFades == [0, 0])
    }

    @Test func theSettingsKeepToFluttersRanges() {
        let defaults = UserDefaults(suiteName: "CrossfadeTests-\(UUID().uuidString)")!
        #expect(CrossfadeSettings(defaults: defaults).seconds == 0)
        #expect(FadeSettings(defaults: defaults).durationMs == 300 && FadeSettings(defaults: defaults).length == 0)
        defaults.set(40, forKey: CrossfadeSettings.secondsKey)
        defaults.set(5000, forKey: FadeSettings.durationKey)
        defaults.set(true, forKey: FadeSettings.enabledKey)
        #expect(CrossfadeSettings(defaults: defaults).seconds == 12)
        #expect(FadeSettings(defaults: defaults).length == 1)
    }
}
