import Foundation

/// N124: an MPEG-4's sample tables looked at before AudioToolbox reads them. A damaged count there can keep Apple's
/// parser busy for ever with its memory growing (a constant sample size with 4 billion samples, or a fragment's
/// run with as many), and nothing can stop it once it's inside: such a file is refused first.
enum MP4Tables {
    /// How deep boxes are followed (the tables lie five deep: `moov`, `trak`, `mdia`, `minf`, `stbl`).
    static let depthLimit = 8
    /// The most samples taken from a table that doesn't list them one by one, unless the file is large enough to hold
    /// them: over six hours of AAC.
    static let unlistedLimit = 1 << 20
    /// The most top-level boxes of a fragmented file looked through (a day and a half in half-second fragments).
    static let fragmentBoxLimit = 1 << 19

    /// Throws for a `moov` (whole, its header included) whose tables say more than their boxes, or the file
    /// (`fileLength`, when it's known), can hold.
    static func check(moov: [UInt8], fileLength: Int64?) throws {
        try walk(moov, 0..<moov.count, depth: 0) { type, body in
            try check(type, moov, body, fileLength: fileLength)
        }
    }

    /// The same for every fragment (`moof`) of the file at `bytes`, and its `moov`.
    static func checkFragments(_ bytes: SongBytes) async throws {
        var offset: Int64 = 0
        for _ in 0..<fragmentBoxLimit {
            let header = try await bytes.readFully(at: offset, count: 16)
            guard let box = MP4Layout.box(header, at: offset, total: bytes.totalLength) else { return }
            if box.type == "moof" || box.type == "moov" {
                guard box.size <= MP4Layout.moovLimit else { throw damaged }
                try check(moov: try await bytes.readFully(at: offset, count: Int(box.size)), fileLength: bytes.totalLength)
            }
            offset = box.end
        }
        throw ToolboxSong.unplayable("too many MP4 boxes")
    }

    private static var damaged: PlayTrouble { ToolboxSong.unplayable("a damaged MP4 table") }

    /// Each box within `range` that isn't a holder of others, by its type and body. A box that says it's longer than
    /// what holds it is looked at as far as that goes: what to make of it is the parser's business.
    private static func walk(_ data: [UInt8], _ range: Range<Int>, depth: Int, _ visit: (String, Range<Int>) throws -> Void) throws {
        guard depth <= depthLimit else { throw ToolboxSong.unplayable("MP4 boxes nested too deep") }
        var at = range.lowerBound
        while range.upperBound - at >= 8 {
            let left = range.upperBound - at
            var size = Int(number(data, at, 4))
            var header = 8
            if size == 1, left >= 16 {
                size = Int(clamping: number(data, at + 8, 8))
                header = 16
            } else if size == 0 {
                size = left
            }
            guard size >= header else { return }
            size = min(size, left)
            let type = String(decoding: data[(at + 4)..<(at + 8)], as: UTF8.self)
            let body = (at + header)..<(at + size)
            switch type {
            case "moov", "trak", "mdia", "minf", "stbl", "edts", "moof", "traf":
                try walk(data, body, depth: depth + 1, visit)
            default:
                try visit(type, body)
            }
            at += size
        }
    }

    private static func check(_ type: String, _ data: [UInt8], _ body: Range<Int>, fileLength: Int64?) throws {
        /// The 32-bit number `at` bytes into the body; nil past its end.
        func word(_ at: Int) -> Int? {
            body.count >= at + 4 ? Int(number(data, body.lowerBound + at, 4)) : nil
        }
        /// `count` entries of `bits` each, after the body's first `start` bytes.
        func fits(_ count: Int, bits: Int, after start: Int) -> Bool {
            (count * bits + 7) / 8 <= body.count - start
        }
        let entryBytes: Int
        switch type {
        case "stsz":
            guard let size = word(4), let count = word(8) else { return }
            if size == 0 {
                guard fits(count, bits: 32, after: 12) else { throw damaged }
            } else if count > unlistedLimit {
                let (total, isTooMuch) = size.multipliedReportingOverflow(by: count)
                guard !isTooMuch, let fileLength, Int64(total) <= fileLength else { throw damaged }
            }
            return
        case "stz2":
            guard let size = word(4), let count = word(8) else { return }
            guard [4, 8, 16].contains(size & 0xFF), fits(count, bits: size & 0xFF, after: 12) else { throw damaged }
            return
        case "trun":
            guard let flags = word(0), let count = word(4) else { return }
            let start = 8 + (flags & 0x1 != 0 ? 4 : 0) + (flags & 0x4 != 0 ? 4 : 0)
            let fields = (flags >> 8 & 0xF).nonzeroBitCount
            guard fields == 0 ? count <= unlistedLimit : fits(count, bits: fields * 32, after: start) else { throw damaged }
            return
        case "stco", "stss": entryBytes = 4
        case "co64", "stts", "ctts": entryBytes = 8
        case "stsc": entryBytes = 12
        default: return
        }
        guard let count = word(4) else { return }
        guard fits(count, bits: entryBytes * 8, after: 8) else { throw damaged }
    }

    static func number(_ data: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
        data[at..<(at + width)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    }
}
