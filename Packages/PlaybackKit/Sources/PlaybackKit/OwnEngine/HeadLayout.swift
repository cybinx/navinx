import Foundation

/// What a song's first bytes say about where its audio starts and what else its start needs (N96), so a head
/// fetched ahead holds everything the own engine reads before its first sound:
/// - **FLAC, MP3, raw AAC:** the audio starts after the metadata blocks or the ID3v2 tags, which the readers step
///   over by their headers: a large picture or cover in between is never needed, so it can be left out of the head.
/// - **MPEG-4 with its `moov` in front:** the parser reads the whole `moov` (its cover too) before the audio.
/// - **MPEG-4 with its `moov` at the end:** the parser reads it first (`MP4Layout`), so the head keeps the file's
///   tail, from where the audio ends.
/// - **WAV, AIFF, CAF:** the parser reads every chunk before the audio's, in order.
///
/// Read from the head's first request only: where a header lies past it, the audio starts there at the earliest
/// (each such place is a header's, so a head made from it is read correctly, at worst a little short).
enum HeadLayout {
    struct Found: Equatable {
        /// Where the audio starts, as far as the bytes show (at the earliest); nil when they don't say.
        var audioStart: Int64?
        /// The readers step over the bytes before `audioStart` by headers (they needn't be in the head).
        var skipsToAudio = false
        /// An MPEG-4's tail, from where its audio ends to the file's end (its `moov`).
        var tail: Range<Int64>?
        /// Where the bytes the readers take before the audio end, when they step over the rest (an MP3's tag headers).
        var readBefore: Int64 = 0
        /// A fragmented MPEG-4 (`moof`, or `mvex` in its `moov`): the own engine doesn't read it, so no head.
        var isFragmented = false
    }

    /// The most top-level boxes, chunks or blocks looked through.
    static let walkLimit = 64

    static func read(_ start: Data, total: Int64, container: AudioContainer) -> Found {
        var found = walked([UInt8](start), total: total, container: container)
        // A header damaged to point past the file's end says nothing of where its audio is (N124).
        if let audio = found.audioStart, audio >= total { found.audioStart = nil }
        return found
    }

    private static func walked(_ bytes: [UInt8], total: Int64, container: AudioContainer) -> Found {
        switch container {
        case .flac: return flac(bytes)
        case .mp3, .adts:
            let walked = tagHeaders(bytes)
            return Found(audioStart: walked.audio, skipsToAudio: true, readBefore: walked.lastHeader + 10)
        case .mp4: return mp4(bytes, total: total)
        case .wave: return chunks(bytes, from: 12, idWidth: 4, sizeWidth: 4, littleEndian: true, audio: "data", audioHeader: 8, total: total)
        case .aiff: return chunks(bytes, from: 12, idWidth: 4, sizeWidth: 4, littleEndian: false, audio: "SSND", audioHeader: 16, total: total)
        case .caf: return chunks(bytes, from: 8, idWidth: 4, sizeWidth: 8, littleEndian: false, audio: "data", audioHeader: 16, total: total)
        }
    }

    /// Past the ID3v2 tags at the start, as the readers step over them (at most 4, as `ToolboxSong`), and where the
    /// last tag header looked at starts.
    private static func tagHeaders(_ bytes: [UInt8]) -> (audio: Int64, lastHeader: Int64) {
        var at: Int64 = 0
        var last: Int64 = 0
        for _ in 0..<4 {
            guard at + 10 <= Int64(bytes.count) else { break }
            last = at
            let length = AudioContainer.tagLength(Array(bytes[Int(at)..<Int(at) + 10]))
            guard length > 0 else { break }
            at += length
        }
        return (at, last)
    }

    private static func flac(_ bytes: [UInt8]) -> Found {
        var at = tagHeaders(bytes).audio
        guard at + 4 <= Int64(bytes.count), Array(bytes[Int(at)..<Int(at) + 4]) == Array("fLaC".utf8) else { return Found() }
        at += 4
        for _ in 0..<walkLimit {
            guard at + 4 <= Int64(bytes.count) else { break }
            let header = Int(at)
            let length = (Int64(bytes[header + 1]) << 16) | (Int64(bytes[header + 2]) << 8) | Int64(bytes[header + 3])
            at += 4 + length
            if bytes[header] & 0x80 != 0 { break }
        }
        return Found(audioStart: at, skipsToAudio: true)
    }

    private static func mp4(_ bytes: [UInt8], total: Int64) -> Found {
        var at: Int64 = 0
        var sawMoov = false
        for _ in 0..<walkLimit {
            guard at + 8 <= Int64(bytes.count), at < total else { break }
            let header = Int(at)
            guard let box = MP4Layout.box(Array(bytes[header..<min(bytes.count, header + 16)]), at: at, total: total) else {
                // A box's 64-bit size past these bytes: nothing more is known; else it's damaged (N124).
                if at + 16 > Int64(bytes.count), number(bytes, header, 4, littleEndian: false) == 1 { break }
                return Found()
            }
            let headerLength: Int64 = number(bytes, header, 4, littleEndian: false) == 1 ? 16 : 8
            switch box.type {
            case "moov":
                sawMoov = true
                if hasChild("mvex", in: bytes, from: at + headerLength, to: min(box.end, Int64(bytes.count))) {
                    return Found(isFragmented: true)
                }
            case "moof":
                return Found(isFragmented: true)
            case "mdat":
                let audio = at + headerLength
                // Its `moov` came first: everything to the audio is read.
                if sawMoov { return Found(audioStart: audio) }
                return Found(audioStart: audio, tail: box.end < total ? box.end..<total : nil)
            default:
                break
            }
            at = box.end
        }
        // The audio's box lies past these bytes: it starts there at the earliest (after a front `moov`).
        return Found(audioStart: sawMoov ? at : nil)
    }

    /// A box of `type` among the boxes from `from` to `to` (those whose headers are in `bytes`).
    private static func hasChild(_ type: String, in bytes: [UInt8], from: Int64, to: Int64) -> Bool {
        var at = from
        for _ in 0..<walkLimit {
            guard at + 8 <= to else { return false }
            let place = Int(at)
            if String(decoding: bytes[(place + 4)..<(place + 8)], as: UTF8.self) == type { return true }
            let size = Int64(number(bytes, place, 4, littleEndian: false))
            guard size >= 8 else { return false }
            at += size
        }
        return false
    }

    private static func chunks(
        _ bytes: [UInt8], from: Int64, idWidth: Int, sizeWidth: Int, littleEndian: Bool, audio: String, audioHeader: Int64,
        total: Int64
    ) -> Found {
        var at = from
        let header = Int64(idWidth + sizeWidth)
        for _ in 0..<walkLimit {
            guard at + header <= Int64(bytes.count) else { break }
            let place = Int(at)
            let id = String(decoding: bytes[place..<(place + idWidth)], as: UTF8.self)
            if id == audio { return Found(audioStart: at + audioHeader) }
            let size = Int64(bitPattern: number(bytes, place + idWidth, sizeWidth, littleEndian: littleEndian))
            guard size >= 0, size < total else { return Found() }
            // RIFF and AIFF chunks are padded to an even length.
            at += header + size + (sizeWidth == 4 ? size & 1 : 0)
        }
        return Found(audioStart: at)
    }

    private static func number(_ bytes: [UInt8], _ at: Int, _ width: Int, littleEndian: Bool) -> UInt64 {
        let slice = bytes[at..<(at + width)]
        return littleEndian
            ? slice.reversed().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            : slice.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}
