import AudioToolbox
import Foundation

/// The kinds of file Navinx's own engine opens (N92): FLAC through its own decoder, the rest through
/// AudioToolbox's parser and decoder (`ToolboxSong`). Known by the file's first bytes, whatever its name.
enum AudioContainer: Sendable, Hashable {
    case flac
    case mp3
    case wave
    case aiff
    case caf
    /// MPEG-4 audio (`.m4a`, `.mp4`, `.m4b`): AAC, HE-AAC or ALAC (N92b).
    case mp4
    /// Raw AAC in ADTS frames (`.aac`) (N92b).
    case adts

    /// The parser's hint for the kind.
    var fileType: AudioFileTypeID {
        switch self {
        case .flac: kAudioFileFLACType
        case .mp3: kAudioFileMP3Type
        case .wave: kAudioFileWAVEType
        case .aiff: kAudioFileAIFFType
        case .caf: kAudioFileCAFType
        case .mp4: kAudioFileM4AType
        case .adts: kAudioFileAAC_ADTSType
        }
    }

    /// The most bytes of ID3v2 tags looked past at a file's start (a tag holds the cover, so it can be large).
    static let tagLimit: Int64 = 64 << 20

    /// The kind `head` (a file's first bytes, from its first byte after any ID3v2 tags) starts as; nil for
    /// anything else (Ogg, WMA, APE, a server's error page).
    static func sniff(_ head: [UInt8]) -> AudioContainer? {
        guard head.count >= 4 else { return nil }
        func text(_ at: Int, _ word: String) -> Bool {
            let letters = Array(word.utf8)
            return head.count >= at + letters.count && Array(head[at..<at + letters.count]) == letters
        }
        if text(0, "fLaC") { return .flac }
        if text(0, "RIFF") || text(0, "RIFX") { return text(8, "WAVE") ? .wave : nil }
        if text(0, "FORM") { return text(8, "AIFF") || text(8, "AIFC") ? .aiff : nil }
        if text(0, "caff") { return .caf }
        if text(4, "ftyp") { return .mp4 }
        if MPEGFrames.mp3Frame(head, at: 0) != nil { return .mp3 }
        if MPEGFrames.adtsFrame(head, at: 0) != nil { return .adts }
        return nil
    }

    /// A file's first bytes, past an ID3v2 tag at its start: what `sniff` looks at. Nil for a file that's missing,
    /// locked or empty.
    static func head(ofFile url: URL) -> [UInt8]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12).map(Array.init), !head.isEmpty else { return nil }
        let tags = tagLength(head)
        guard tags > 0, (try? handle.seek(toOffset: UInt64(tags))) != nil,
              let after = try? handle.read(upToCount: 12).map(Array.init) else { return head }
        return after
    }

    /// How many bytes of ID3v2 tags start `head` (0 for none): what follows is the file itself.
    static func tagLength(_ head: [UInt8]) -> Int64 {
        guard head.count >= 10, head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 else { return 0 }
        let size = head[6...9].reduce(Int64(0)) { ($0 << 7) | Int64($1 & 0x7F) }
        return 10 + size + (head[5] & 0x10 != 0 ? 10 : 0)
    }

    /// The kind the server's listing names (suffix and MIME type): only when every clue given agrees, and at
    /// least one is given.
    static func named(suffix: String?, contentType: String?) -> AudioContainer? {
        let suffix = suffix.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        let type = contentType
            .map { String($0.split(separator: ";", maxSplits: 1).first ?? "").lowercased().trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let bySuffix = suffix.map { suffixes[$0] }
        let byType = type.map { contentTypes[$0] }
        switch (bySuffix, byType) {
        case (nil, nil): return nil
        case (let one?, nil): return one
        case (nil, let one?): return one
        case (let one?, let other?): return one == other ? one : nil
        }
    }

    private static let suffixes: [String: AudioContainer] = [
        "flac": .flac, "mp3": .mp3, "wav": .wave, "wave": .wave, "aif": .aiff, "aiff": .aiff, "aifc": .aiff,
        "caf": .caf, "m4a": .mp4, "m4b": .mp4, "mp4": .mp4, "aac": .adts,
    ]
    private static let contentTypes: [String: AudioContainer] = [
        "audio/flac": .flac, "audio/x-flac": .flac,
        "audio/mpeg": .mp3, "audio/mp3": .mp3, "audio/mpeg3": .mp3, "audio/x-mpeg": .mp3, "audio/x-mp3": .mp3,
        "audio/wav": .wave, "audio/x-wav": .wave, "audio/wave": .wave, "audio/vnd.wave": .wave,
        "audio/aiff": .aiff, "audio/x-aiff": .aiff, "audio/x-caf": .caf,
        "audio/mp4": .mp4, "audio/m4a": .mp4, "audio/x-m4a": .mp4, "audio/aac": .adts, "audio/aacp": .adts,
        "audio/x-aac": .adts,
    ]
}

/// MPEG audio frames read by their headers (N92): where an MP3's (or an ADTS file's) frames start, for exact seeks
/// once its bytes are here.
enum MPEGFrames {
    private static let bitRates: [[Int]] = [
        // MPEG-1 Layer III, then MPEG-2 and 2.5 Layer III (kbit/s; 0 is free format, not taken).
        [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0],
        [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0],
    ]
    private static let sampleRates: [[Int]] = [[44100, 48000, 32000], [22050, 24000, 16000], [11025, 12000, 8000]]

    struct Frame: Equatable {
        var length: Int
        var sampleRate: Int
    }

    /// The MP3 (MPEG Layer III) frame whose header is at `at`, or nil.
    static func mp3Frame(_ bytes: [UInt8], at: Int) -> Frame? {
        bytes.withUnsafeBufferPointer { mp3Frame($0, at: at) }
    }

    static func mp3Frame(_ bytes: UnsafeBufferPointer<UInt8>, at: Int) -> Frame? {
        guard at >= 0, at + 4 <= bytes.count, bytes[at] == 0xFF, bytes[at + 1] & 0xE0 == 0xE0 else { return nil }
        let version = (bytes[at + 1] >> 3) & 3      // 0: 2.5, 2: 2, 3: 1
        let layer = (bytes[at + 1] >> 1) & 3        // 1: Layer III
        let rateIndex = Int(bytes[at + 2] >> 4)
        let sampleIndex = Int((bytes[at + 2] >> 2) & 3)
        guard version != 1, layer == 1, rateIndex != 0, rateIndex != 15, sampleIndex != 3 else { return nil }
        let isOne = version == 3
        let bitRate = bitRates[isOne ? 0 : 1][rateIndex] * 1000
        let sampleRate = sampleRates[version == 3 ? 0 : version == 2 ? 1 : 2][sampleIndex]
        let padding = Int((bytes[at + 2] >> 1) & 1)
        let length = (isOne ? 144 : 72) * bitRate / sampleRate + padding
        return Frame(length: length, sampleRate: sampleRate)
    }

    /// The first MP3 frame that two more follow, where each says it ends (N124): a sync word in the sound, or in what's
    /// left of a frame cut in half, has none. Looked for from `index` on, which moves past what can't be one; nil when
    /// more bytes are needed to tell. `isEnd`: no more will come, so one frame after it is enough.
    static func firstFrame(_ bytes: [UInt8], from index: inout Int, isEnd: Bool) -> Int? {
        bytes.withUnsafeBufferPointer { buffer in
            while index + 4 <= buffer.count {
                var at = index, count = 0, rate: Int?
                while count < 3, let frame = mp3Frame(buffer, at: at), rate == nil || frame.sampleRate == rate {
                    rate = frame.sampleRate
                    count += 1
                    at += frame.length
                }
                if count == 3 { return index }
                if count > 0, at + 4 > buffer.count {
                    if !isEnd { return nil }
                    if count == 2 { return index }
                }
                index += 1
            }
            return nil
        }
    }

    private static let adtsRates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    /// The ADTS frame (one AAC packet) whose header is at `at`, or nil.
    static func adtsFrame(_ bytes: [UInt8], at: Int) -> Frame? {
        bytes.withUnsafeBufferPointer { adtsFrame($0, at: at) }
    }

    static func adtsFrame(_ bytes: UnsafeBufferPointer<UInt8>, at: Int) -> Frame? {
        guard at >= 0, at + 7 <= bytes.count, bytes[at] == 0xFF, bytes[at + 1] & 0xF6 == 0xF0 else { return nil }
        let rateIndex = Int((bytes[at + 2] >> 2) & 0x0F)
        let length = (Int(bytes[at + 3] & 0x03) << 11) | (Int(bytes[at + 4]) << 3) | Int(bytes[at + 5] >> 5)
        let headerLength = bytes[at + 1] & 1 == 1 ? 7 : 9
        // More than one block of AAC in a frame would be more than one packet: not read here.
        guard rateIndex < adtsRates.count, length > headerLength, bytes[at + 6] & 0x03 == 0 else { return nil }
        return Frame(length: length, sampleRate: adtsRates[rateIndex])
    }
}
