import Foundation

/// An MPEG-4 file's top-level boxes, for the parser (N92b). `AudioFileStream` reads in order and needs the
/// `moov` (the song's description and packet table) before the `mdat` (its audio); a file written with the
/// `moov` last is read as if it came first: the `moov` is fetched from the end by a range request, its chunk
/// offsets moved by its own length, and set in front of the audio (`ParserBytes`).
enum MP4Layout {
    /// The most top-level boxes looked through, and the largest `moov` and head before the audio taken.
    static let boxLimit = 64
    static let moovLimit: Int64 = 32 << 20
    static let headLimit: Int64 = 1 << 20

    struct Box {
        var type: String
        var offset: Int64
        var size: Int64
        /// The byte after it: never past what an offset can be (`box`).
        var end: Int64 { offset + size }
    }

    /// The box whose first bytes are `header` (16 of them, 8 where the file ends), at `offset`; nil when that isn't one:
    /// too few bytes, a size smaller than its own header, or one no offset can hold (N124). `total` (the file's length,
    /// or its holder's end) is how far a box of size 0 goes.
    static func box(_ header: [UInt8], at offset: Int64, total: Int64?) -> Box? {
        guard header.count >= 8 else { return nil }
        var size = Int64(MP4Tables.number(header, 0, 4))
        var least: Int64 = 8
        if size == 1 {
            guard header.count >= 16, let long = Int64(exactly: MP4Tables.number(header, 8, 8)) else { return nil }
            size = long
            least = 16
        } else if size == 0 {
            // To the file's end.
            size = (total ?? offset) - offset
        }
        guard size >= least, !offset.addingReportingOverflow(size).overflow else { return nil }
        return Box(type: String(decoding: header[4..<8], as: UTF8.self), offset: offset, size: size)
    }

    /// How the parser reads the file at `bytes`: as it is, or with its `moov` moved in front of its `mdat`.
    static func parserBytes(_ bytes: SongBytes) async throws -> ParserBytes {
        var offset: Int64 = 0
        var mdat: Box?
        for _ in 0..<boxLimit {
            if let total = bytes.totalLength, offset >= total { break }
            let header = try await bytes.readFully(at: offset, count: 16)
            guard header.count >= 8 else { break }
            guard let box = Self.box(header, at: offset, total: bytes.totalLength) else { throw ToolboxSong.unplayable("a damaged MP4 box") }
            switch box.type {
            case "moov":
                if try await hasChild("mvex", of: box, bytes: bytes) { throw fragmented(bytes) }
                guard box.size <= moovLimit else { throw ToolboxSong.unplayable("an MP4 description too large") }
                // The parser reads it whole before the audio anyway; its tables are looked at first (N124).
                let description = try await bytes.readFully(at: box.offset, count: Int(box.size))
                guard description.count == Int(box.size) else { throw ToolboxSong.unplayable("an MP4 description cut short") }
                try MP4Tables.check(moov: description, fileLength: bytes.totalLength)
                // Before the audio: the file's own order will do.
                guard let mdat else { return ParserBytes() }
                return try await moved(box, description, before: mdat, bytes: bytes)
            case "moof":
                throw fragmented(bytes)
            case "mdat":
                if mdat == nil { mdat = box }
            default:
                break
            }
            offset = box.end
        }
        throw ToolboxSong.unplayable("no MP4 description (moov)")
    }

    /// N99 (D384): whether the file at `bytes` is a fragmented MPEG-4 (a `moof` before any `moov`, or `mvex` in
    /// its `moov`), by its box headers only. A downloaded one is read by `FragmentedFileSong`.
    static func isFragmented(_ bytes: SongBytes) async throws -> Bool {
        var offset: Int64 = 0
        for _ in 0..<boxLimit {
            if let total = bytes.totalLength, offset >= total { return false }
            let header = try await bytes.readFully(at: offset, count: 16)
            guard let box = Self.box(header, at: offset, total: bytes.totalLength) else { return false }
            switch box.type {
            case "moov": return try await hasChild("mvex", of: box, bytes: bytes)
            case "moof": return true
            default: offset = box.end
            }
        }
        return false
    }

    /// N98 (D383): a fragmented MPEG-4 (`moof` boxes; `mvex` in the `moov` says they follow). Its `moov` has no
    /// packet table, so a stream of it has no length or seeks here: it's given back, and noted so the song is asked
    /// from the server as a transcode from now on (`TranscodeOnlySongs`).
    static func fragmented(_ bytes: SongBytes) -> PlayTrouble {
        TranscodeOnlySongs.shared.note(bytes.url)
        return ToolboxSong.unplayable("a fragmented MP4")
    }

    /// Whether `parent`'s boxes include one of `type`: read by their headers only.
    private static func hasChild(_ type: String, of parent: Box, bytes: SongBytes) async throws -> Bool {
        var offset = parent.offset + 8
        for _ in 0..<boxLimit {
            guard parent.end - offset >= 8 else { return false }
            let header = try await bytes.readFully(at: offset, count: 16)
            guard let box = Self.box(header, at: offset, total: parent.end) else { return false }
            if box.type == type { return true }
            offset = box.end
        }
        return false
    }

    /// The parser's bytes with `moov` (its bytes: `description`) set before `mdat`.
    private static func moved(_ moov: Box, _ description: [UInt8], before mdat: Box, bytes: SongBytes) async throws -> ParserBytes {
        guard mdat.offset <= headLimit else { throw ToolboxSong.unplayable("an MP4 too large to reorder") }
        var description = description
        let front = try await bytes.readFully(at: 0, count: Int(mdat.offset))
        guard front.count == Int(mdat.offset) else { throw PlayTrouble(message: "The file is cut short") }
        try shiftChunkOffsets(&description, in: 0..<description.count, by: moov.size)
        // Parser offsets past the moved `moov` are the file's, less its length; the audio ends where it began.
        return ParserBytes(head: front + description, shift: -moov.size, end: moov.offset + moov.size)
    }

    /// Adds `delta` to every chunk offset (`stco`, `co64`) in the boxes within `range` of `data`.
    static func shiftChunkOffsets(_ data: inout [UInt8], in range: Range<Int>, by delta: Int64, depth: Int = 0) throws {
        guard depth <= MP4Tables.depthLimit else { throw ToolboxSong.unplayable("MP4 boxes nested too deep") }
        var at = range.lowerBound
        while at + 8 <= range.upperBound {
            var size = Int(MP4Tables.number(data, at, 4))
            let type = String(decoding: data[(at + 4)..<(at + 8)], as: UTF8.self)
            var header = 8
            if size == 1 {
                guard at + 16 <= range.upperBound else { return }
                size = Int(clamping: MP4Tables.number(data, at + 8, 8))
                header = 16
            } else if size == 0 {
                size = range.upperBound - at
            }
            guard size >= header, size <= range.upperBound - at else { throw ToolboxSong.unplayable("a damaged MP4 box") }
            switch type {
            case "moov", "trak", "mdia", "minf", "stbl", "edts":
                try shiftChunkOffsets(&data, in: (at + header)..<(at + size), by: delta, depth: depth + 1)
            case "stco", "co64":
                let width = type == "stco" ? 4 : 8
                let body = at + header
                guard body + 8 <= at + size else { break }
                let count = Int(MP4Tables.number(data, body + 4, 4))
                guard body + 8 + count * width <= at + size else { throw ToolboxSong.unplayable("a damaged chunk table") }
                for index in 0..<count {
                    let place = body + 8 + index * width
                    let (value, isTooFar) = Int64(clamping: MP4Tables.number(data, place, width)).addingReportingOverflow(delta)
                    guard !isTooFar, value >= 0, width == 8 || value <= Int64(UInt32.max) else {
                        throw ToolboxSong.unplayable("a chunk offset out of range")
                    }
                    for byte in 0..<width { data[place + byte] = UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - byte))) }
                }
            default:
                break
            }
            at += size
        }
    }
}
