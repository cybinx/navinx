import CoreAudioTypes
import Foundation

/// What a FLAC file says about itself before its audio (N87): STREAMINFO and SEEKTABLE.
struct FLACStreamInfo: Sendable, Equatable {
    var sampleRate = 0
    var channels = 0
    var bitsPerSample = 0
    /// 0 when the file doesn't say.
    var totalSamples: Int64 = 0
    var minBlock = 0
    var maxBlock = 0
    /// The samples in every frame but the last of a file whose frames are numbered (not the samples): what a frame's
    /// number is counted in. The first frame's own size (`FLACSong`), else the largest: some encoders count the short
    /// last frame in the smallest (N124).
    var fixedBlock = 0
    /// The MD5 of the decoded audio, as the encoder wrote it (all zero when it didn't).
    var md5: [UInt8] = []
    /// The byte where the first audio frame starts.
    var audioOffset: Int64 = 0
    /// SEEKTABLE points, as absolute byte offsets.
    var seekPoints: [FLACAnchor] = []

    var duration: TimeInterval { sampleRate > 0 ? Double(totalSamples) / Double(sampleRate) : 0 }
    /// What the own engine's feed needs of it (N91, `SongDecoder`).
    var format: SongFormat {
        SongFormat(
            sampleRate: sampleRate, channels: channels, channelLayout: FLACFormat.channelLayout(channels),
            frameCount: totalSamples
        )
    }
    /// No frame is longer than this (twice its samples stored as they are): a "frame" that asks for more
    /// is damage, not a frame.
    var frameLimit: Int { max(64 * 1024, maxBlock * channels * (bitsPerSample + 1) / 8 * 2 + 1024) }
}

/// A frame known to start at `offset` with `sample` first.
struct FLACAnchor: Sendable, Equatable {
    var sample: Int64
    var offset: Int64
}

enum FLACTrouble: Error, Equatable {
    /// Not a FLAC file, or one this decoder doesn't take (fewer than 8 bits).
    case unplayable(String)
    /// The file stops before what it promised.
    case cutShort
}

struct FLACFrameHeader {
    var blockSize = 0
    var sampleRate = 0
    var channels = 0
    var assignment = 0
    var bitsPerSample = 0
    var firstSample: Int64 = 0
    var headerBytes = 0
}

enum FLACHeaderResult {
    case header(FLACFrameHeader)
    case needsMore
    case invalid
}

enum FLACFrameResult {
    case frame(FLACFrameHeader, bytes: Int)
    case needsMore
    case invalid
}

enum FLACFormat {
    /// The most metadata blocks read before the file counts as damaged, and the longest block kept.
    static let blockLimit = 4096
    static let keptBlockLimit = 1 << 20

    /// Reads the metadata blocks through `read` (offset, count → exactly that many bytes, or it throws),
    /// asking only for the blocks it wants, so a large picture is never waited for.
    static func readInfo(read: (Int64, Int) async throws -> [UInt8]) async throws -> FLACStreamInfo {
        var at: Int64 = 0
        var head = try await read(0, 10)
        guard head.count == 10 else { throw FLACTrouble.cutShort }
        if head[0] == 0x49, head[1] == 0x44, head[2] == 0x33 {   // an ID3v2 tag in front
            let size = (Int64(head[6] & 0x7f) << 21) | (Int64(head[7] & 0x7f) << 14)
                | (Int64(head[8] & 0x7f) << 7) | Int64(head[9] & 0x7f)
            at = 10 + size
            head = try await read(at, 4)
        }
        guard head.count >= 4, head[0] == 0x66, head[1] == 0x4C, head[2] == 0x61, head[3] == 0x43 else {
            throw FLACTrouble.unplayable("not FLAC")
        }
        at += 4
        var info = FLACStreamInfo()
        var relative: [FLACAnchor] = []
        var blocks = 0
        while true {
            blocks += 1
            guard blocks <= blockLimit else { throw FLACTrouble.unplayable("too many metadata blocks") }
            let header = try await read(at, 4)
            guard header.count == 4 else { throw FLACTrouble.cutShort }
            let type = header[0] & 0x7f
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            if type == 0 {
                guard length >= 34, length <= keptBlockLimit else { throw FLACTrouble.unplayable("bad STREAMINFO") }
                let block = try await read(at + 4, length)
                guard block.count >= 34 else { throw FLACTrouble.cutShort }
                info.minBlock = (Int(block[0]) << 8) | Int(block[1])
                info.maxBlock = (Int(block[2]) << 8) | Int(block[3])
                var packed: UInt64 = 0
                for index in 10..<18 { packed = (packed << 8) | UInt64(block[index]) }
                info.sampleRate = Int(packed >> 44)
                info.channels = Int((packed >> 41) & 0x7) + 1
                info.bitsPerSample = Int((packed >> 36) & 0x1f) + 1
                info.totalSamples = Int64(packed & ((1 << 36) - 1))
                info.md5 = Array(block[18..<34])
            } else if type == 3, length <= keptBlockLimit {
                let block = try await read(at + 4, length)
                var index = 0
                while index + 18 <= block.count {
                    var sample: UInt64 = 0, offset: UInt64 = 0
                    for step in 0..<8 {
                        sample = (sample << 8) | UInt64(block[index + step])
                        offset = (offset << 8) | UInt64(block[index + 8 + step])
                    }
                    // All ones marks a placeholder point.
                    if sample != UInt64.max, sample < UInt64(Int64.max), offset < UInt64(Int64.max) {
                        relative.append(FLACAnchor(sample: Int64(sample), offset: Int64(offset)))
                    }
                    index += 18
                }
            }
            at += 4 + Int64(length)
            if header[0] & 0x80 != 0 { break }
        }
        info.fixedBlock = info.maxBlock
        guard info.sampleRate > 0, info.maxBlock >= 16, info.minBlock <= info.maxBlock else {
            throw FLACTrouble.unplayable("no STREAMINFO")
        }
        guard SongFormat.wholeRate(Double(info.sampleRate)) != nil else { throw FLACTrouble.unplayable("\(info.sampleRate) Hz") }
        // Up to 8 channels and 32 bits (N91): all FLAC can hold; fewer than 8 bits isn't read here.
        guard info.bitsPerSample >= 8, info.bitsPerSample <= 32 else {
            throw FLACTrouble.unplayable("\(info.bitsPerSample) bits")
        }
        info.audioOffset = at
        info.seekPoints = relative.map { FLACAnchor(sample: $0.sample, offset: at &+ $0.offset) }
        return info
    }

    /// A frame header at `bytes`, checked by its CRC-8 and against the stream's own format.
    static func parseHeader(_ bytes: UnsafePointer<UInt8>, _ count: Int, info: FLACStreamInfo) -> FLACHeaderResult {
        if count < 2 { return .needsMore }
        guard bytes[0] == 0xFF, bytes[1] & 0xFE == 0xF8 else { return .invalid }
        if count < 5 { return .needsMore }
        let isVariable = bytes[1] & 1 == 1
        let blockCode = Int(bytes[2] >> 4), rateCode = Int(bytes[2] & 0x0f)
        let assignment = Int(bytes[3] >> 4), sizeCode = Int((bytes[3] >> 1) & 0x7)
        guard blockCode != 0, rateCode != 15, assignment <= 10, sizeCode != 3, bytes[3] & 1 == 0 else { return .invalid }
        var index = 4
        // The frame or sample number, coded like UTF-8.
        let first = bytes[index]
        var number: Int64
        var extra = 0
        if first < 0x80 {
            number = Int64(first)
        } else {
            let ones = (~first).leadingZeroBitCount
            guard ones >= 2, ones <= 7 else { return .invalid }
            extra = ones - 1
            number = ones == 7 ? 0 : Int64(first & (0x7f >> UInt8(ones)))
        }
        index += 1
        if count < index + extra { return .needsMore }
        for _ in 0..<extra {
            guard bytes[index] & 0xC0 == 0x80 else { return .invalid }
            number = (number << 6) | Int64(bytes[index] & 0x3f)
            index += 1
        }
        var header = FLACFrameHeader()
        switch blockCode {
        case 1: header.blockSize = 192
        case 2...5: header.blockSize = 576 << (blockCode - 2)
        case 6:
            if count < index + 1 { return .needsMore }
            header.blockSize = Int(bytes[index]) + 1
            index += 1
        case 7:
            if count < index + 2 { return .needsMore }
            header.blockSize = ((Int(bytes[index]) << 8) | Int(bytes[index + 1])) + 1
            index += 2
        default: header.blockSize = 256 << (blockCode - 8)
        }
        switch rateCode {
        case 0: header.sampleRate = info.sampleRate
        case 1: header.sampleRate = 88200
        case 2: header.sampleRate = 176400
        case 3: header.sampleRate = 192000
        case 4: header.sampleRate = 8000
        case 5: header.sampleRate = 16000
        case 6: header.sampleRate = 22050
        case 7: header.sampleRate = 24000
        case 8: header.sampleRate = 32000
        case 9: header.sampleRate = 44100
        case 10: header.sampleRate = 48000
        case 11: header.sampleRate = 96000
        case 12:
            if count < index + 1 { return .needsMore }
            header.sampleRate = Int(bytes[index]) * 1000
            index += 1
        case 13:
            if count < index + 2 { return .needsMore }
            header.sampleRate = (Int(bytes[index]) << 8) | Int(bytes[index + 1])
            index += 2
        default:
            if count < index + 2 { return .needsMore }
            header.sampleRate = ((Int(bytes[index]) << 8) | Int(bytes[index + 1])) * 10
            index += 2
        }
        if count < index + 1 { return .needsMore }
        guard FrameChecks.crc8(bytes, index) == bytes[index] else { return .invalid }
        index += 1
        header.assignment = assignment
        header.channels = assignment < 8 ? assignment + 1 : 2
        switch sizeCode {
        case 0: header.bitsPerSample = info.bitsPerSample
        case 1: header.bitsPerSample = 8
        case 2: header.bitsPerSample = 12
        case 4: header.bitsPerSample = 16
        case 5: header.bitsPerSample = 20
        case 6: header.bitsPerSample = 24
        default: header.bitsPerSample = 32
        }
        guard header.sampleRate == info.sampleRate, header.channels == info.channels,
              header.bitsPerSample == info.bitsPerSample, header.blockSize <= info.maxBlock else { return .invalid }
        header.firstSample = isVariable ? number : number * Int64(info.fixedBlock)
        header.headerBytes = index
        return .header(header)
    }

    /// FLAC's channel order for `channels`, as Core Audio names it: the layouts the system's own FLAC reading
    /// gives (checked for 3–8 channels, N91).
    static func channelLayout(_ channels: Int) -> AudioChannelLayoutTag {
        switch channels {
        case 1: kAudioChannelLayoutTag_Mono
        case 2: kAudioChannelLayoutTag_Stereo
        case 3: kAudioChannelLayoutTag_WAVE_3_0      // L R C
        case 4: kAudioChannelLayoutTag_WAVE_4_0_B    // L R, back L R
        case 5: kAudioChannelLayoutTag_WAVE_5_0_A    // L R C, surround L R
        case 6: kAudioChannelLayoutTag_WAVE_5_1_A    // L R C LFE, surround L R
        case 7: kAudioChannelLayoutTag_WAVE_6_1      // L R C LFE, back C, side L R
        case 8: kAudioChannelLayoutTag_WAVE_7_1      // L R C LFE, back L R, side L R
        default: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)
        }
    }
}

/// Decodes FLAC frames one at a time into `planes` (one run of samples per channel). Used by one task at
/// a time. The samples are 64-bit (N91): a 32-bit file's side channel and its predictions need more than 32.
final class FLACFrameReader {
    let info: FLACStreamInfo
    let planes: [UnsafeMutablePointer<Int64>]

    init(info: FLACStreamInfo) {
        self.info = info
        planes = (0..<info.channels).map { _ in
            let plane = UnsafeMutablePointer<Int64>.allocate(capacity: info.maxBlock + 32)
            plane.initialize(repeating: 0, count: info.maxBlock + 32)
            return plane
        }
    }

    deinit {
        for plane in planes { plane.deallocate() }
    }

    /// The frame starting at `bytes`. `.needsMore` when the `count` bytes stop before its end; `.invalid`
    /// when this isn't a frame (a false sync, or damage: its CRC-16 fails).
    func decode(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> FLACFrameResult {
        let header: FLACFrameHeader
        switch FLACFormat.parseHeader(bytes, count, info: info) {
        case .needsMore: return .needsMore
        case .invalid: return .invalid
        case .header(let parsed): header = parsed
        }
        var cursor = BitCursor(bytes, count: count, at: header.headerBytes)
        let size = header.blockSize
        for channel in 0..<header.channels {
            var bits = header.bitsPerSample
            // The side channel of a stereo pair carries one bit more.
            if (header.assignment == 8 && channel == 1) || (header.assignment == 9 && channel == 0)
                || (header.assignment == 10 && channel == 1) { bits += 1 }
            guard cursor.read(1) == 0 else { return cursor.overran ? .needsMore : .invalid }
            let type = Int(cursor.read(6))
            var wasted = 0
            if cursor.read(1) == 1 { wasted = cursor.unary() + 1 }
            bits -= wasted
            guard bits > 0, bits <= 33 else { return cursor.overran ? .needsMore : .invalid }
            let out = planes[channel]
            if type == 0 {
                let value = cursor.readWide(bits)
                for index in 0..<size { out[index] = value }
            } else if type == 1 {
                for index in 0..<size { out[index] = cursor.readWide(bits) }
            } else if type >= 8, type <= 12 {
                let order = type - 8
                guard order <= size else { return .invalid }
                for index in 0..<order { out[index] = cursor.readWide(bits) }
                guard readResidual(&cursor, out, order: order, size: size) else {
                    return cursor.overran ? .needsMore : .invalid
                }
                restoreFixed(out, order: order, size: size)
            } else if type >= 32 {
                let order = type - 31
                guard order <= size else { return .invalid }
                for index in 0..<order { out[index] = cursor.readWide(bits) }
                let precision = Int(cursor.read(4)) + 1
                guard precision != 16 else { return cursor.overran ? .needsMore : .invalid }
                let shift = Int(cursor.readSigned(5))
                guard shift >= 0 else { return cursor.overran ? .needsMore : .invalid }
                var coefficients = [Int32](repeating: 0, count: 32)
                for index in 0..<order { coefficients[index] = cursor.readSigned(precision) }
                guard readResidual(&cursor, out, order: order, size: size) else {
                    return cursor.overran ? .needsMore : .invalid
                }
                coefficients.withUnsafeBufferPointer { buffer in
                    if let base = buffer.baseAddress {
                        restoreLinear(out, base, order: order, shift: shift, size: size)
                    }
                }
            } else {
                return cursor.overran ? .needsMore : .invalid
            }
            if wasted > 0 {
                for index in 0..<size { out[index] = out[index] << Int64(wasted) }
            }
            if cursor.overran { return .needsMore }
        }
        cursor.alignToByte()
        let end = cursor.byteIndex
        if end + 2 > count || cursor.overran { return .needsMore }
        let wanted = (UInt16(bytes[end]) << 8) | UInt16(bytes[end + 1])
        guard FrameChecks.crc16(bytes, end) == wanted else { return .invalid }
        // Undo the stereo coding.
        if header.assignment == 8 {
            let left = planes[0], side = planes[1]
            for index in 0..<size { side[index] = left[index] &- side[index] }
        } else if header.assignment == 9 {
            let side = planes[0], right = planes[1]
            for index in 0..<size { side[index] = side[index] &+ right[index] }
        } else if header.assignment == 10 {
            let mid = planes[0], side = planes[1]
            for index in 0..<size {
                let difference = side[index]
                let sum = (mid[index] << 1) | (difference & 1)
                mid[index] = (sum &+ difference) >> 1
                side[index] = (sum &- difference) >> 1
            }
        }
        return .frame(header, bytes: end + 2)
    }

    @inline(__always)
    private func readResidual(_ cursor: inout BitCursor, _ out: UnsafeMutablePointer<Int64>, order: Int, size: Int) -> Bool {
        let method = Int(cursor.read(2))
        guard method < 2 else { return false }
        let parameterBits = method == 0 ? 4 : 5
        let escape = method == 0 ? 15 : 31
        let partitionOrder = Int(cursor.read(4))
        let partitions = 1 << partitionOrder
        guard size & (partitions - 1) == 0 || partitionOrder == 0,
              (size >> partitionOrder) >= order || partitionOrder == 0 else { return false }
        var index = order
        for partition in 0..<partitions {
            var count = partitionOrder == 0 ? size - order : (size >> partitionOrder)
            if partition == 0, partitionOrder != 0 { count -= order }
            guard count >= 0, index + count <= size else { return false }
            let parameter = Int(cursor.read(parameterBits))
            if parameter == escape {
                let bits = Int(cursor.read(5))
                for _ in 0..<count {
                    out[index] = Int64(cursor.readSigned(bits))
                    index += 1
                }
            } else {
                for _ in 0..<count {
                    let quotient = UInt32(truncatingIfNeeded: cursor.unary())
                    let folded = (quotient &<< UInt32(parameter)) | cursor.read(parameter)
                    // A residual fits 32 bits, whatever the samples' width (FLAC's rule).
                    out[index] = Int64(Int32(bitPattern: folded >> 1) ^ -Int32(bitPattern: folded & 1))
                    index += 1
                }
                if cursor.ranOut { return false }
            }
        }
        return true
    }

    @inline(__always)
    private func restoreFixed(_ samples: UnsafeMutablePointer<Int64>, order: Int, size: Int) {
        switch order {
        case 1:
            for index in 1..<max(1, size) { samples[index] = samples[index] &+ samples[index - 1] }
        case 2:
            for index in 2..<max(2, size) {
                samples[index] = samples[index] &+ 2 &* samples[index - 1] &- samples[index - 2]
            }
        case 3:
            for index in 3..<max(3, size) {
                samples[index] = samples[index] &+ 3 &* samples[index - 1] &- 3 &* samples[index - 2] &+ samples[index - 3]
            }
        case 4:
            for index in 4..<max(4, size) {
                samples[index] = samples[index] &+ 4 &* samples[index - 1] &- 6 &* samples[index - 2]
                    &+ 4 &* samples[index - 3] &- samples[index - 4]
            }
        default:
            break
        }
    }

    /// In 64 bits throughout: up to 33-bit samples, 15-bit coefficients and order 32 fit with room to spare.
    @inline(__always)
    private func restoreLinear(
        _ samples: UnsafeMutablePointer<Int64>, _ coefficients: UnsafePointer<Int32>, order: Int, shift: Int, size: Int
    ) {
        let shift = Int64(shift)
        for index in order..<max(order, size) {
            var sum: Int64 = 0
            for step in 0..<order { sum = sum &+ Int64(coefficients[step]) &* samples[index - 1 - step] }
            samples[index] = samples[index] &+ (sum &>> shift)
        }
    }
}
