// The Mac's bridge (M1), headless: what Control Center is told, and the output watch's reading.
#if os(macOS)
import AppKit
import CoreAudio
@preconcurrency import MediaPlayer
import Testing
@testable import PlaybackKit

@MainActor
@Suite(.serialized) struct MacBridgeTests {
    /// The song, its cover and the playback state reach Control Center; the state follows a pause
    /// (macOS needs it set by hand).
    @Test func itPublishesTheSongAndThePlaybackState() async throws {
        let rig = try Rig()
        let cover = NSImage(size: NSSize(width: 64, height: 64))
        let bridge = SystemMediaBridge(player: rig.player, artwork: { _ in cover })
        rig.player.playSong(song("b"), playlist: songs("a", "b", "c"), startIndex: 1)
        let center = MPNowPlayingInfoCenter.default()
        #expect(await eventually { center.nowPlayingInfo?[MPMediaItemPropertyArtwork] != nil })
        #expect(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String == "Song b")
        #expect(center.playbackState == .playing)
        rig.player.pause()
        #expect(center.playbackState == .paused)
        let artwork = try #require(center.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        #expect(artwork.image(at: NSSize(width: 32, height: 32)) != nil)
        #expect(MPRemoteCommandCenter.shared().togglePlayPauseCommand.isEnabled)
        #expect(MPRemoteCommandCenter.shared().changeShuffleModeCommand.isEnabled)
        withExtendedLifetime(bridge) {}
    }

    /// The default output is one of the Mac's devices (what the watch compares on a change).
    @Test func theOutputWatchReadsTheDevices() {
        let device = OutputDeviceWatch.defaultOutput()
        #expect(device.map { OutputDeviceWatch.allDevices().contains($0) } == true)
        #expect(OutputDeviceWatch.headphones == 0x6864_706E)
    }

    /// The old device gone pauses, but never when the new one is an AirPlay speaker (M22, D421).
    @Test func aMoveToAnAirPlaySpeakerIsNotALoss() {
        #expect(OutputDeviceWatch.isLost(isOldHere: false, newTransport: kAudioDeviceTransportTypeBuiltIn))
        #expect(!OutputDeviceWatch.isLost(isOldHere: true, newTransport: kAudioDeviceTransportTypeBuiltIn))
        #expect(!OutputDeviceWatch.isLost(isOldHere: false, newTransport: kAudioDeviceTransportTypeAirPlay))
        #expect(OutputDeviceWatch.defaultOutput().flatMap { OutputDeviceWatch.transport(of: $0) } != nil)
    }
}
#endif
