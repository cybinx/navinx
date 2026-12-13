import Foundation
import Testing
import SubsonicKit
@testable import PlaybackKit

/// N85 (D354): precise timing off for a streamed MP3 or AAC the server sends untouched. N86 (D356): off for a streamed
/// FLAC sent untouched while it plays from its top; a seek, or a start elsewhere, takes a precise item.
@Suite struct PreciseTimingTests {
    private typealias Options = TranscodingSettings.StreamOptions

    private func timing(_ suffix: String?, _ contentType: String? = nil, _ stream: Options = .init()) -> SongSource.Timing {
        PreciseTiming.timing(isFile: false, suffix: suffix, contentType: contentType, stream: stream)
    }

    @Test func aStreamedMP3OrAACGoesWithout() {
        #expect(timing("mp3", "audio/mpeg") == .progressive)
        #expect(timing("MP3") == .progressive)
        #expect(timing(nil, "audio/mpeg; charset=binary") == .progressive)
        #expect(timing("m4a", "audio/mp4") == .progressive)
        #expect(timing("mp4") == .progressive)
        #expect(timing("aac", "audio/aac") == .progressive)
        // "Original" asked for by name is the untouched file.
        #expect(timing("mp3", nil, Options(format: "raw")) == .progressive)
    }

    @Test func aStreamedFLACGoesWithoutFromItsTop() {
        #expect(timing("flac", "audio/flac") == .progressiveFromStart)
        #expect(timing("FLAC") == .progressiveFromStart)
        #expect(timing(nil, "audio/x-flac") == .progressiveFromStart)
        #expect(timing("flac", nil, Options(format: "raw")) == .progressiveFromStart)
    }

    @Test func otherLosslessUnknownAndContradictoryKeepIt() {
        // Not measured without it: kept exact.
        #expect(timing("wav", "audio/x-wav") == .precise)
        #expect(timing("aiff") == .precise)
        #expect(timing("ogg", "audio/ogg") == .precise)
        #expect(timing("opus") == .precise)
        // The clues disagree, or say nothing.
        #expect(timing("mp3", "audio/flac") == .precise)
        #expect(timing("flac", "audio/mpeg") == .precise)
        #expect(timing(nil, nil) == .precise)
        #expect(timing(" ", "") == .precise)
    }

    @Test func aStreamTheServerMayTranscodeKeepsIt() {
        #expect(timing("mp3", nil, Options(maxBitRate: 192, format: "mp3")) == .precise)
        #expect(timing("flac", nil, Options(maxBitRate: 128, format: "aac")) == .precise)
        #expect(timing("m4a", nil, Options(format: "opus")) == .precise)
        // A bit rate alone: the server picks the format.
        #expect(timing("mp3", nil, Options(maxBitRate: 320)) == .precise)
        #expect(timing("flac", nil, Options(maxBitRate: 320)) == .precise)
    }

    @Test func aDownloadedFileAlwaysKeepsIt() {
        #expect(PreciseTiming.timing(isFile: true) == .precise)
        #expect(PreciseTiming.timing(isFile: true, suffix: "mp3", contentType: "audio/mpeg") == .precise)
        #expect(PreciseTiming.timing(isFile: true, suffix: "flac", contentType: "audio/flac") == .precise)
    }

    /// Where an item starts decides its asset; a seek on an item without precise timing needs a new one only where
    /// the song's timing wants it there.
    @Test func theStartAndASeekDecideTheItem() {
        #expect(PreciseTiming.isWanted(.precise, start: 0))
        #expect(PreciseTiming.isWanted(.precise, start: 40))
        #expect(!PreciseTiming.isWanted(.progressive, start: 0))
        #expect(!PreciseTiming.isWanted(.progressive, start: 40))
        #expect(!PreciseTiming.isWanted(.progressiveFromStart, start: 0))
        #expect(PreciseTiming.isWanted(.progressiveFromStart, start: 40))
        #expect(PreciseTiming.isWanted(.progressiveFromStart, start: 0.25))

        // A FLAC from its top: a seek into it swaps, a seek back to 0 doesn't, and once precise it never does again.
        #expect(PreciseTiming.seekNeedsPreciseItem(.progressiveFromStart, itemIsPrecise: false, target: 82))
        #expect(!PreciseTiming.seekNeedsPreciseItem(.progressiveFromStart, itemIsPrecise: false, target: 0))
        #expect(!PreciseTiming.seekNeedsPreciseItem(.progressiveFromStart, itemIsPrecise: true, target: 82))
        // An MP3 or AAC seeks as it is; a precise song already is.
        #expect(!PreciseTiming.seekNeedsPreciseItem(.progressive, itemIsPrecise: false, target: 82))
        #expect(!PreciseTiming.seekNeedsPreciseItem(.precise, itemIsPrecise: true, target: 82))
    }

    private func typed(_ id: String, _ suffix: String, _ contentType: String) -> Song {
        var made = song(id)
        made.suffix = suffix
        made.contentType = contentType
        return made
    }

    /// The player hands the engine each song's timing: the current, the next, and the next with a crossfade (which
    /// `CrossfadeEngine` loads into its second player as given).
    @MainActor
    @Test func thePlayerPassesEachSongsTiming() throws {
        let mp3 = typed("a", "mp3", "audio/mpeg")
        let flac = typed("b", "flac", "audio/flac")
        let rig = try Rig()
        rig.player.playSong(mp3, playlist: [mp3, flac])
        #expect(rig.engine.loadedSources.last?.timing == .progressive)
        #expect(rig.engine.nextSource?.timing == .progressiveFromStart)

        let crossfading = try Rig()
        crossfading.defaults.set(6, forKey: CrossfadeSettings.secondsKey)
        let other = typed("c", "mp3", "audio/mpeg")
        crossfading.player.playSong(flac, playlist: [flac, other])
        #expect(crossfading.engine.crossfade != nil)
        #expect(crossfading.engine.loadedSources.last?.timing == .progressiveFromStart)
        #expect(crossfading.engine.nextSource?.timing == .progressive)

        // Transcoded, the MP3 keeps it.
        let transcoded = try Rig()
        transcoded.defaults.set(true, forKey: TranscodingSettings.enabledKey)
        transcoded.defaults.set(192, forKey: TranscodingSettings.wifiBitRateKey)
        transcoded.defaults.set(192, forKey: TranscodingSettings.mobileBitRateKey)
        transcoded.player.playSong(mp3, playlist: [mp3])
        #expect(transcoded.engine.loadedSources.last?.timing == .precise)

        // Downloaded, the same MP3 keeps it.
        let downloaded = try Rig()
        downloaded.player.localFile = { URL(filePath: "/tmp/\($0.id).mp3") }
        downloaded.player.playSong(mp3, playlist: [mp3])
        #expect(downloaded.engine.loadedSources.last?.timing == .precise)
    }
}
