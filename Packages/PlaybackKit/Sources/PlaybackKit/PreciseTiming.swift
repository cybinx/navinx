import Foundation

/// N85 (D354), N86 (D356): when a song's asset asks AVFoundation for precise duration and timing
/// (`AVURLAssetPreferPreciseDurationAndTimingKey`).
///
/// With it, the player can read a streamed file from end to end before the item is ready (an 8.5 MB MP3 through a
/// 20 Mbit/s link: 7.8 s to start with it, 1.2 s without; a FLAC on the Mac 6.8–50 s with it, about 1 s without).
///
/// - **MP3 and AAC streamed untouched** go without it and play as their bytes arrive, as Navidrome's web player does.
///   The cost, accepted by the owner: an MP3's encoder delay and padding aren't trimmed, so each change between
///   streamed MP3s keeps 13–47 ms of silence.
/// - **FLAC streamed untouched** goes without it from the song's start: played from 0 and never moved it keeps its
///   right length and joins the next song on time. A seek on such an item lands seconds wrong and its clock runs past
///   the end (a FLAC without a seek table, and with one), so any seek, and a start anywhere but 0, takes a new item
///   with it, for the price of a whole-file read then.
/// - **Everything else keeps it,** as before: WAV and AIFF, Ogg and Opus (not measured), a downloaded file (exact
///   gapless), a stream the server may transcode, and anything unknown or contradictory.
enum PreciseTiming {
    /// Formats that play as their bytes arrive, by suffix.
    static let progressiveSuffixes: Set<String> = ["mp3", "aac", "m4a", "mp4"]
    /// The same formats by MIME type, without parameters.
    static let progressiveContentTypes: Set<String> = [
        "audio/mpeg", "audio/mp3", "audio/mpeg3", "audio/x-mpeg", "audio/x-mp3",
        "audio/aac", "audio/aacp", "audio/x-aac",
        "audio/mp4", "audio/m4a", "audio/x-m4a",
    ]
    /// Formats that play as their bytes arrive from their start only (N86), by suffix and by MIME type.
    static let fromStartSuffixes: Set<String> = ["flac"]
    static let fromStartContentTypes: Set<String> = ["audio/flac", "audio/x-flac"]

    /// `stream`: the transcoding asked for in the stream's address (`TranscodingSettings.streamOptions`).
    static func timing(
        isFile: Bool,
        suffix: String? = nil,
        contentType: String? = nil,
        stream: TranscodingSettings.StreamOptions = .init()
    ) -> SongSource.Timing {
        if isFile { return .precise }
        guard arrivesUntouched(stream) else { return .precise }
        if matches(suffix: suffix, contentType: contentType, suffixes: progressiveSuffixes, types: progressiveContentTypes) {
            return .progressive
        }
        if matches(suffix: suffix, contentType: contentType, suffixes: fromStartSuffixes, types: fromStartContentTypes) {
            return .progressiveFromStart
        }
        return .precise
    }

    /// Whether an item made to start at `start` seconds asks for precise timing.
    static func isWanted(_ timing: SongSource.Timing, start: TimeInterval) -> Bool {
        switch timing {
        case .precise: true
        case .progressive: false
        case .progressiveFromStart: start > 0
        }
    }

    /// Whether a seek to `target` on an item made without precise timing needs a new item that has it (N86). A seek
    /// to 0 lands where a start from the top would, so it stays an ordinary seek.
    static func seekNeedsPreciseItem(_ timing: SongSource.Timing, itemIsPrecise: Bool, target: TimeInterval) -> Bool {
        !itemIsPrecise && isWanted(timing, start: target)
    }

    /// `format=raw` is always the original file. A bit rate (with any other format, or none, when the server picks
    /// one) can have the server transcode, so it counts as transcoded. No options at all: the original.
    private static func arrivesUntouched(_ stream: TranscodingSettings.StreamOptions) -> Bool {
        if let format = stream.format?.lowercased() { return format == "raw" }
        return stream.maxBitRate == nil
    }

    /// Only when every clue given says so, and at least one is given.
    private static func matches(
        suffix: String?, contentType: String?, suffixes: Set<String>, types: Set<String>
    ) -> Bool {
        let suffix = suffix.map(clean).flatMap { $0.isEmpty ? nil : $0 }
        let type = contentType
            .map { clean(String($0.split(separator: ";", maxSplits: 1).first ?? "")) }
            .flatMap { $0.isEmpty ? nil : $0 }
        guard suffix != nil || type != nil else { return false }
        if let suffix, !suffixes.contains(suffix) { return false }
        if let type, !types.contains(type) { return false }
        return true
    }

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
