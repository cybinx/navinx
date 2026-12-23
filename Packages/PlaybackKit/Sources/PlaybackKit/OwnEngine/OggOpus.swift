import AudioToolbox
import Foundation

/// One Ogg page's header (N94; RFC 3533): where it lies, what it holds, and the granule position after its last
/// packet that ends on it.
struct OggPage: Sendable, Equatable {
    /// The page's first byte in the song's bytes.
    var offset: Int64
    /// The segment table: each packet is a run of 255s ended by a smaller value.
    var lacing: [UInt8]
    /// For Opus, the 48 kHz sample after the last packet ending on this page (pre-skip included); -1 when none ends on it.
    var granule: Int64
    var flags: UInt8
    var serial: UInt32

    var headerLength: Int { 27 + lacing.count }
    var bodyLength: Int { lacing.reduce(0) { $0 + Int($1) } }
    /// The byte after the page.
    var end: Int64 { offset + Int64(headerLength + bodyLength) }
    /// Its first bytes finish a packet begun on the page before.
    var isContinued: Bool { flags & 0x01 != 0 }
    /// The stream's last page.
    var isLast: Bool { flags & 0x04 != 0 }

    /// The header at the start of `head` (27 bytes at least), less its segment table: nil if it isn't one.
    static func fixedHeader(_ head: [UInt8]) -> (flags: UInt8, granule: Int64, serial: UInt32, segments: Int)? {
        guard head.count >= 27, head[0] == 0x4F, head[1] == 0x67, head[2] == 0x67, head[3] == 0x53, head[4] == 0 else { return nil }
        func little(_ at: Int, _ count: Int) -> UInt64 {
            (0..<count).reduce(UInt64(0)) { $0 | UInt64(head[at + $1]) << (8 * UInt64($1)) }
        }
        return (head[5], Int64(bitPattern: little(6, 8)), UInt32(little(14, 4)), Int(head[26]))
    }

    /// The page at `offset` in `bytes`, waiting for its header to arrive; nil at the end of the bytes or where there's
    /// no page.
    static func read(_ bytes: SongBytes, at offset: Int64) async throws -> OggPage? {
        let head = try await bytes.readFully(at: offset, count: 27)
        guard let fixed = fixedHeader(head) else { return nil }
        let lacing = try await bytes.readFully(at: offset + 27, count: fixed.segments)
        guard lacing.count == fixed.segments else { return nil }
        return OggPage(offset: offset, lacing: lacing, granule: fixed.granule, flags: fixed.flags, serial: fixed.serial)
    }

    /// The page's packets as ranges of its body: the first may finish one begun before (`isContinued`), the last may
    /// go on in the next page (`isOpenAtEnd`).
    var packetRanges: (ranges: [Range<Int>], isOpenAtEnd: Bool) {
        var ranges: [Range<Int>] = []
        var start = 0, at = 0
        for value in lacing {
            at += Int(value)
            if value < 255 {
                ranges.append(start..<at)
                start = at
            }
        }
        let isOpen = lacing.last == 255
        if isOpen { ranges.append(start..<at) }
        return (ranges, isOpen)
    }
}

/// Opus's own words about a packet (RFC 6716, 3.1): how many 48 kHz samples it holds, from its first byte (and
/// its second for a code 3 packet).
enum OpusPacket {
    /// The most a packet may hold (120 ms), and the most bytes that takes (48 frames of 1275, and their lengths): past
    /// them it's damage (N124).
    static let sampleLimit = 5760
    static let byteLimit = 64 * 1024

    static func samples(_ packet: [UInt8]) -> Int {
        packet.withUnsafeBufferPointer { samples($0) }
    }

    static func samples(_ packet: UnsafeBufferPointer<UInt8>) -> Int {
        guard let toc = packet.first else { return 0 }
        let config = Int(toc >> 3)
        let frameSize: Int
        if config < 12 {
            frameSize = [480, 960, 1920, 2880][config & 3]
        } else if config < 16 {
            frameSize = [480, 960][config & 1]
        } else {
            frameSize = [120, 240, 480, 960][config & 3]
        }
        let frames: Int
        switch toc & 3 {
        case 0: frames = 1
        case 1, 2: frames = 2
        default: frames = packet.count > 1 ? Int(packet[1] & 0x3F) : 0
        }
        return frames * frameSize
    }
}

/// What an Ogg Opus stream says about itself (N94; RFC 7845).
struct OpusInfo: Sendable {
    var channels: Int
    /// Samples at the start that aren't the song (the encoder's look-ahead): dropped.
    var preSkip: Int64
    /// The header's output gain, as a multiplier (1 for none).
    var gain: Float
    var serial: UInt32
    /// The first audio page's first byte.
    var firstAudio: Int64
    /// The granule position of the first audio sample (0 for a stream from its start).
    var firstSample: Int64
    var format: SongFormat

    /// The sample in the stream's own count (pre-skip included) a song frame is at.
    func granule(of frame: Int64) -> Int64 { frame + preSkip }
}

/// An Ogg Opus stream decoded for Navinx's own engine (N94): a small Ogg page reader of our own, and AudioToolbox's
/// Opus decoder (`AudioConverter`, `kAudioFormatOpus`) to the engine's floats. The pre-skip is dropped and the last
/// page's granule cuts the end, as RFC 7845 asks. Seeks are exact: from a page found over the bytes here, with
/// 80 ms decoded before the target and dropped. Mono and stereo (channel mapping 0), as a server's transcode sends.
final class OggOpusSong: SongDecoder, SongPlaces, @unchecked Sendable {
    /// Apple's Opus decoder drops the stream's first 120 samples by itself (at its start and after a reset), and
    /// says nothing of it (`kAudioConverterPrimeInfo` is 0; the prime method can't be set): its first output is the
    /// stream's 121st sample. Checked against ffmpeg's and libopus's reading of the same file (N94, `OggOpusTests`).
    static let decoderLead: Int64 = 120

    let bytes: SongBytes
    private let lock = NSLock()
    private var opening: Task<OpusInfo, any Error>?
    /// Audio pages read so far, in order from the first: where each starts, and the sample before it.
    private var pages: [(offset: Int64, startSample: Int64, isContinued: Bool)] = []
    private var scanAt: Int64?
    /// The granule position before the page at `scanAt`.
    private var scanGranule: Int64 = 0
    private var hasScanEnded = false

    /// Samples decoded and dropped before a seek's target, for the decoder to settle (RFC 7845, 4.6).
    static let preroll: Int64 = 3840
    static let sampleRate = 48000

    init(bytes: SongBytes) {
        self.bytes = bytes
    }

    func open() async throws -> SongFormat {
        try await info().format
    }

    func makeReader() async throws -> any SongReader {
        try OggOpusReader(song: self, info: try await info())
    }

    func info() async throws -> OpusInfo {
        let task = lock.withLock { () -> Task<OpusInfo, any Error> in
            if let opening { return opening }
            let task = Task<OpusInfo, any Error> { try await self.readInfo() }
            opening = task
            return task
        }
        do {
            return try await task.value
        } catch {
            lock.withLock { if opening == task { opening = nil } }
            throw error
        }
    }

    private func readInfo() async throws -> OpusInfo {
        guard let first = try await OggPage.read(bytes, at: 0) else { throw ToolboxSong.unplayable("not an Ogg stream") }
        let head = try await bytes.readFully(at: first.offset + Int64(first.headerLength), count: first.bodyLength)
        guard head.count >= 19, Array(head[0..<8]) == Array("OpusHead".utf8) else {
            throw ToolboxSong.unplayable("an Ogg stream that isn't Opus")
        }
        let channels = Int(head[9])
        let preSkip = Int64(head[10]) | Int64(head[11]) << 8
        let gainQ8 = Int16(bitPattern: UInt16(head[16]) | UInt16(head[17]) << 8)
        let mapping = head[18]
        guard head[8] >> 4 == 0, (1...2).contains(channels), mapping == 0 else {
            throw ToolboxSong.unplayable("Opus with \(channels) channels (mapping \(mapping))")
        }
        // Past the comment header, which ends on the page where its packet ends.
        var at = first.end
        var page: OggPage
        repeat {
            guard let next = try await OggPage.read(bytes, at: at) else { throw ToolboxSong.unplayable("no Opus audio") }
            page = next
            at = next.end
        } while page.lacing.last == 255 || page.lacing.isEmpty
        let firstAudio = at
        // The first sample's place: the first audio page's granule, less what its packets hold.
        var firstSample: Int64 = 0
        if let audio = try await OggPage.read(bytes, at: firstAudio), audio.granule >= 0, !audio.isContinued {
            let body = try await bytes.readFully(at: audio.offset + Int64(audio.headerLength), count: audio.bodyLength)
            let layout = audio.packetRanges
            let complete = layout.isOpenAtEnd ? layout.ranges.dropLast() : layout.ranges[...]
            let held = complete.reduce(Int64(0)) { sum, range in
                guard range.upperBound <= body.count else { return sum }
                return sum + Int64(OpusPacket.samples(Array(body[range])))
            }
            firstSample = max(0, audio.granule - held)
            guard firstSample <= SongFormat.frameLimit else { throw ToolboxSong.unplayable("Opus from sample \(firstSample)") }
        }
        let format = SongFormat(
            sampleRate: Self.sampleRate, channels: channels, channelLayout: FLACFormat.channelLayout(channels), frameCount: 0
        )
        let info = OpusInfo(
            channels: channels, preSkip: preSkip, gain: pow(10, Float(gainQ8) / (20 * 256)), serial: first.serial,
            firstAudio: firstAudio, firstSample: firstSample, format: format
        )
        // The decoder is made once here, so a system without it gives the song back before playing.
        _ = try Self.decoder(info)
        return info
    }

    static func decoder(_ info: OpusInfo) throws -> ToolboxDecoder {
        let input = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatOpus, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 960, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(info.channels), mBitsPerChannel: 0, mReserved: 0
        )
        return try ToolboxDecoder(input: input, cookie: [], channels: info.channels, sampleRate: sampleRate)
    }

    // MARK: Where pages start

    /// Reads page headers on from the last one known, over bytes already here only, until a page past `sample` is
    /// known (or the bytes here end).
    private func scanPages(through sample: Int64, info: OpusInfo) async throws {
        let state = lock.withLock { () -> (start: Int64, granule: Int64)? in
            if scanAt == nil {
                scanAt = info.firstAudio
                scanGranule = info.firstSample
            }
            if hasScanEnded { return nil }
            if let last = pages.last, last.startSample > sample { return nil }
            return scanAt.map { ($0, scanGranule) }
        }
        guard let state else { return }
        var place: Int64? = state.start
        var granule = state.granule
        var found: [(offset: Int64, startSample: Int64, isContinued: Bool)] = []
        var hasEnded = false
        while let at = place {
            guard let page = try await pageHere(at: at) else {
                hasEnded = bytes.totalLength.map { at >= $0 } ?? false
                break
            }
            guard page.serial == info.serial else {
                hasEnded = true
                break
            }
            found.append((at, granule, page.isContinued))
            // -1 after a page where no packet ends: the next page's start isn't known.
            granule = page.granule
            place = page.end
            if page.isLast {
                hasEnded = true
                place = nil
            }
            if granule > sample { break }
        }
        let reached = place
        lock.withLock {
            guard scanAt == state.start else { return }
            pages += found
            if let reached { scanAt = reached }
            scanGranule = granule
            if hasEnded { hasScanEnded = true }
        }
    }

    /// The page at `offset` when it's all here; nil otherwise.
    private func pageHere(at offset: Int64) async throws -> OggPage? {
        guard bytes.has(offset, count: 27) else { return nil }
        let head = try await bytes.readFully(at: offset, count: 27)
        guard let fixed = OggPage.fixedHeader(head), bytes.has(offset + 27, count: fixed.segments) else { return nil }
        guard let page = try await OggPage.read(bytes, at: offset), bytes.has(offset, count: page.headerLength + page.bodyLength)
        else { return nil }
        return page
    }

    /// Where to decode from to reach song frame `frame` exactly: the last page known that starts a packet afresh, at
    /// least the preroll before it; its offset and the song frame of its first sample.
    func startPlace(for frame: Int64, info: OpusInfo) async throws -> (offset: Int64, frame: Int64) {
        let target = info.granule(of: frame) - Self.preroll
        try await scanPages(through: target, info: info)
        return lock.withLock {
            var chosen = (offset: info.firstAudio, frame: info.firstSample - info.preSkip)
            for page in pages where page.startSample >= 0 && !page.isContinued {
                if page.startSample > target { break }
                chosen = (page.offset, page.startSample - info.preSkip)
            }
            return chosen
        }
    }

    /// N94: whether a seek to `frame` plays at once from bytes already here.
    func isHere(frame: Int64) async throws -> Bool {
        let info = try await info()
        if bytes.isHere(from: info.firstAudio) { return true }
        let target = info.granule(of: frame)
        try await scanPages(through: target, info: info)
        return lock.withLock { hasScanEnded || scanGranule > target }
    }
}

/// Reads one `OggOpusSong` from a place on, as interleaved floats. One run's own.
final class OggOpusReader: SongReader {
    let song: OggOpusSong
    let info: OpusInfo
    private let packets = PacketHolder()
    private var decoder: ToolboxDecoder
    private let feeder: ToolboxFeeder
    /// The next page's first byte.
    private var pageAt: Int64
    /// A packet begun on a page and going on in the next.
    private var partial: [UInt8] = []
    /// The song frame of the decoder's next output.
    private var nextFrame: Int64
    /// Song frames before this are decoded and dropped (the pre-skip, a seek's preroll).
    private var dropBefore: Int64 = 0
    /// Where the song ends, from the last page's granule (RFC 7845's end trim).
    private var endFrame: Int64?
    private var isInputEnded = false
    private var hasEnded = false
    /// Samples handed to the decoder and not yet given back.
    private var pendingSamples = 0

    static let pieceFrames = 4096

    var format: SongFormat { info.format }

    init(song: OggOpusSong, info: OpusInfo) throws {
        self.song = song
        self.info = info
        decoder = try OggOpusSong.decoder(info)
        feeder = ToolboxFeeder(parser: packets, bytesPerFrame: 0)
        pageAt = info.firstAudio
        nextFrame = info.firstSample - info.preSkip + OggOpusSong.decoderLead
    }

    func seek(to frame: Int64) async throws {
        let frame = max(0, frame)
        let place = try await song.startPlace(for: frame, info: info)
        packets.dropPackets()
        partial = []
        pendingSamples = 0
        decoder = try OggOpusSong.decoder(info)
        feeder.reset()
        pageAt = place.offset
        nextFrame = place.frame + OggOpusSong.decoderLead
        dropBefore = frame
        isInputEnded = false
        hasEnded = false
    }

    /// The next page's packets go to the decoder's queue; false at the end of the bytes.
    private func takePage() async throws -> Bool {
        guard let page = try await OggPage.read(song.bytes, at: pageAt) else { return false }
        guard page.serial == info.serial else { return false }
        let body = try await song.bytes.readFully(at: page.offset + Int64(page.headerLength), count: page.bodyLength)
        guard body.count == page.bodyLength else { return false }
        pageAt = page.end
        let layout = page.packetRanges
        for (index, range) in layout.ranges.enumerated() {
            var packet = Array(body[range])
            if index == 0 {
                if page.isContinued {
                    // The end of a packet begun on the page before; with nothing begun (a start mid-stream), dropped.
                    guard !partial.isEmpty else { continue }
                    packet = partial + packet
                }
                partial = []
            }
            if index == layout.ranges.count - 1, layout.isOpenAtEnd {
                // One that never ends is dropped, not gathered for ever.
                partial = packet.count <= OpusPacket.byteLimit ? packet : []
                continue
            }
            queue(packet)
        }
        if page.isLast || (song.bytes.totalLength.map { page.end >= $0 } ?? false), page.granule >= 0 {
            endFrame = page.granule - info.preSkip
        }
        if page.isLast { isInputEnded = true }
        return true
    }

    private func queue(_ packet: [UInt8]) {
        let samples = OpusPacket.samples(packet)
        guard samples > 0, samples <= OpusPacket.sampleLimit else { return }
        packets.descriptions.append(AudioStreamPacketDescription(
            mStartOffset: Int64(packets.packetBytes.count), mVariableFramesInPacket: samples == 960 ? 0 : UInt32(samples),
            mDataByteSize: UInt32(packet.count)
        ))
        packets.packetBytes += packet
        packets.packetCount += 1
        pendingSamples += samples
    }

    func read() async throws -> PCMPiece? {
        while true {
            try Task.checkCancellation()
            if hasEnded { return nil }
            if let endFrame, nextFrame >= endFrame { return nil }
            if !isInputEnded, pendingSamples < Self.pieceFrames {
                if try await !takePage() { isInputEnded = true }
                continue
            }
            if isInputEnded { feeder.isInputEnded = true }
            let samples = try decoder.decode(capacity: max(Self.pieceFrames, pendingSamples + 5760), feeder: feeder)
            pendingSamples = 0
            let count = samples.count / info.channels
            if count == 0 {
                if feeder.hasSaidEnd || isInputEnded {
                    hasEnded = true
                    return nil
                }
                continue
            }
            let first = nextFrame
            nextFrame += Int64(count)
            var from = 0
            if first < dropBefore { from = Int(min(Int64(count), dropBefore - first)) }
            var to = count
            if let endFrame { to = Int(max(0, min(Int64(count), endFrame - first))) }
            guard to > from else { continue }
            let channels = info.channels
            var piece = from == 0 && to == count ? samples : Array(samples[from * channels..<to * channels])
            if info.gain != 1 {
                for index in piece.indices { piece[index] *= info.gain }
            }
            return PCMPiece(frame: first + Int64(from), count: to - from, samples: piece)
        }
    }
}
