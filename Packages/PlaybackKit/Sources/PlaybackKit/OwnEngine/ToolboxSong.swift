import AudioToolbox
import Foundation

/// The bytes a song's parser reads (N92): the song's own, from a place on, with a head of our own in front
/// where the file's order won't do. An MP3's ID3 tags are left out (the parser starts at its first frame, so
/// a large cover is never fetched to start it).
struct ParserBytes: Sendable {
    /// Bytes of our own at the parser's start.
    var head: [UInt8] = []
    /// The file's offset for a parser offset at or past `head`: the parser's offset plus `shift`.
    var shift: Int64 = 0
    /// Where the parser's bytes end (nil: where the file does).
    var end: Int64?

    func fileOffset(_ offset: Int64) -> Int64 { offset + shift }

    /// The parser's end, as far as it's known: `end`, or the file's length seen from the parser.
    func end(_ bytes: SongBytes) -> Int64? {
        end ?? bytes.totalLength.map { $0 &- shift }
    }

    /// 1...`count` bytes at the parser's `offset`; empty at the end.
    func read(_ bytes: SongBytes, at offset: Int64, count: Int) async throws -> [UInt8] {
        var count = count
        if let end {
            guard offset < end else { return [] }
            count = Int(min(Int64(count), end - offset))
        }
        if offset < head.count {
            let from = Int(offset)
            return Array(head[from..<min(head.count, from + count)])
        }
        return try await bytes.read(at: fileOffset(offset), count: count)
    }
}

/// Packets cut and not yet handed to the decoder: their bytes, and where each lies in them (none for plain PCM).
/// The parser's (N92), or an Ogg reader's (N94).
class PacketHolder {
    var packetBytes: [UInt8] = []
    var descriptions: [AudioStreamPacketDescription] = []
    var packetCount = 0

    func dropPackets() {
        packetBytes.removeAll(keepingCapacity: true)
        descriptions.removeAll(keepingCapacity: true)
        packetCount = 0
    }
}

/// AudioToolbox's file parser (`AudioFileStream`), fed bytes in order: it reads the format, then cuts the
/// audio into packets, which it keeps here when `keepsPackets` (for the decoder).
final class StreamParser: PacketHolder {
    private(set) var stream: AudioFileStreamID?
    fileprivate(set) var isReady = false
    var keepsPackets = false
    /// Packets cut since the parser opened, or since `countAnew`.
    private(set) var cutCount: Int64 = 0

    init(fileType: AudioFileTypeID) throws {
        super.init()
        let client = Unmanaged.passUnretained(self).toOpaque()
        var made: AudioFileStreamID?
        let status = AudioFileStreamOpen(client, parserHeard, parserCut, fileType, &made)
        guard status == noErr, let made else { throw ToolboxSong.unplayable("the parser didn't open (\(status))") }
        stream = made
    }

    deinit {
        if let stream { AudioFileStreamClose(stream) }
    }

    /// `chunk` follows the bytes before it, or (`discontinuous`) starts where a seek put the parser.
    func parse(_ chunk: [UInt8], discontinuous: Bool = false) throws {
        guard let stream, !chunk.isEmpty else { return }
        let status = chunk.withUnsafeBytes {
            AudioFileStreamParseBytes(stream, UInt32($0.count), $0.baseAddress, discontinuous ? .discontinuity : [])
        }
        guard status == noErr else { throw ToolboxSong.unplayable("the parser stopped (\(ToolboxSong.code(status)))") }
    }

    func value<Value>(_ property: AudioFileStreamPropertyID, _ empty: Value) -> Value? {
        guard let stream else { return nil }
        var value = empty
        var size = UInt32(MemoryLayout<Value>.size)
        return AudioFileStreamGetProperty(stream, property, &size, &value) == noErr ? value : nil
    }

    func data(_ property: AudioFileStreamPropertyID) -> [UInt8]? {
        guard let stream else { return nil }
        var size: UInt32 = 0
        var isWritable: DarwinBoolean = false
        guard AudioFileStreamGetPropertyInfo(stream, property, &size, &isWritable) == noErr, size > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: Int(size))
        let status = out.withUnsafeMutableBytes { AudioFileStreamGetProperty(stream, property, &size, $0.baseAddress!) }
        return status == noErr ? Array(out.prefix(Int(size))) : nil
    }

    /// Where `packet` starts, from the audio's first byte, and whether that's only an estimate.
    func seek(packet: Int64) -> (offset: Int64, isEstimated: Bool)? {
        guard let stream, isReady else { return nil }
        var offset: Int64 = 0
        var flags = AudioFileStreamSeekFlags()
        guard AudioFileStreamSeek(stream, packet, &offset, &flags) == noErr, offset >= 0 else { return nil }
        return (offset, flags.contains(.offsetIsEstimated))
    }

    /// The next packets cut follow a seek.
    func countAnew() { cutCount = 0 }

    fileprivate func take(
        _ byteCount: UInt32, _ count: UInt32, _ data: UnsafeRawPointer, _ found: UnsafeMutablePointer<AudioStreamPacketDescription>?
    ) {
        cutCount += Int64(count)
        guard keepsPackets else { return }
        let source = UnsafeRawBufferPointer(start: data, count: Int(byteCount))
        if let found {
            for index in 0..<Int(count) {
                var description = found[index]
                let start = Int(description.mStartOffset), size = Int(description.mDataByteSize)
                guard start >= 0, size > 0, start <= source.count, size <= source.count - start else { continue }
                description.mStartOffset = Int64(packetBytes.count)
                packetBytes.append(contentsOf: source[start..<start + size])
                descriptions.append(description)
                packetCount += 1
            }
        } else {
            packetBytes.append(contentsOf: source)
            packetCount += Int(count)
        }
    }
}

private func parserHeard(
    _ client: UnsafeMutableRawPointer, _ stream: AudioFileStreamID, _ property: AudioFileStreamPropertyID,
    _ flags: UnsafeMutablePointer<AudioFileStreamPropertyFlags>
) {
    let parser = Unmanaged<StreamParser>.fromOpaque(client).takeUnretainedValue()
    if property == kAudioFileStreamProperty_ReadyToProducePackets { parser.isReady = true }
}

private func parserCut(
    _ client: UnsafeMutableRawPointer, _ byteCount: UInt32, _ count: UInt32, _ data: UnsafeRawPointer,
    _ descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
) {
    Unmanaged<StreamParser>.fromOpaque(client).takeUnretainedValue().take(byteCount, count, data, descriptions)
}

/// What a song says about itself, once its parser has read its format (N92).
struct ToolboxInfo: Sendable {
    var container: AudioContainer
    /// What the decoder takes in (for HE-AAC, the format with its doubled rate, not the core's).
    var input: AudioStreamBasicDescription
    var cookie: [UInt8]
    var format: SongFormat
    var bytes: ParserBytes
    /// The parser's offset of the first packet.
    var dataOffset: Int64
    /// Song frames per packet (1 for PCM).
    var framesPerPacket: Int64
    /// For PCM: the bytes of one frame. 0 for compressed audio.
    var bytesPerFrame: Int64
    /// Frames decoded before the song's first (an encoder's delay): dropped.
    var priming: Int64
    /// The song's length is the file's own word (else an estimate from its bit rate, and nothing is cut at it).
    var isLengthExact: Bool
    /// Packets decoded and dropped before a seek's: what the decoder needs to be exact there.
    var preroll: Int64
    /// The packets the file's own table lists (an MPEG-4's): after the last there's no more sound, whatever follows it.
    /// 0 when it has none.
    var packetCount: Int64 = 0
    /// The length is the server's listing's (N124): the file says none, and what the parser makes of it is wrong.
    var isLengthListed = false

    var isPCM: Bool { input.mFormatID == kAudioFormatLinearPCM }
}

/// One song decoded through AudioToolbox for Navinx's own engine (N92): MP3, WAV, AIFF and CAF; AAC, HE-AAC and
/// ALAC in MPEG-4, and AAC in ADTS (N92b). Its parser
/// (`AudioFileStream`) reads bytes fed from `SongBytes`, a stream and a file alike; its decoder
/// (`AudioConverter`) gives the engine's 32-bit floats. Gapless from the file's own word (an MP3's LAME
/// header, an M4A's iTunSMPB or edit list); seeks exact by arithmetic for PCM, by the packet table for MPEG-4,
/// and for an MP3 (or ADTS) wherever its frames are known (its bytes up to there are here: played, fetched or
/// downloaded), estimated from its header elsewhere (D375).
final class ToolboxSong: SongDecoder, SongPlaces, @unchecked Sendable {
    let bytes: SongBytes
    let container: AudioContainer
    /// N94, a transcode: a seek to a place whose bytes aren't here yet waits for them (decoding on from the last
    /// place known), so it lands exactly, instead of starting from the parser's estimate.
    let waitsForExactPlace: Bool
    /// The song's length in the server's listing (N124).
    let listedDuration: TimeInterval?
    private let lock = NSLock()
    private var opening: Task<ToolboxInfo, any Error>?
    /// The parser that read the format, kept for its estimates of where a packet starts.
    private var seeker: StreamParser?
    /// Where each MP3 frame starts (parser offsets), from the first on, as far as they've been read.
    private var frameStarts: [Int64] = []
    private var scanAt: Int64?
    private var hasScanEnded = false

    /// The most bytes fed to the parser before it must know the format.
    static let headerLimit: Int64 = 16 << 20
    /// The most bytes of damage passed over looking for the next MP3 frame before the index stops there.
    static let scanSkipLimit = 64 * 1024

    init(bytes: SongBytes, container: AudioContainer, waitsForExactPlace: Bool = false, listedDuration: TimeInterval? = nil) {
        self.bytes = bytes
        self.container = container
        self.waitsForExactPlace = waitsForExactPlace
        self.listedDuration = listedDuration
    }

    static func unplayable(_ reason: String) -> PlayTrouble {
        PlayTrouble(message: "Not playable here: \(reason)", isUnplayable: true)
    }

    static func code(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let letters = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        if letters.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) { return String(decoding: letters, as: UTF8.self) }
        return "\(status)"
    }

    func open() async throws -> SongFormat {
        try await info().format
    }

    func makeReader() async throws -> any SongReader {
        let info = try await info()
        let reader = try ToolboxReader(song: self, info: info)
        try await reader.readHeader()
        return reader
    }

    /// The format, read once. A failure isn't kept: the next call reads again.
    func info() async throws -> ToolboxInfo {
        let task = lock.withLock { () -> Task<ToolboxInfo, any Error> in
            if let opening { return opening }
            let task = Task<ToolboxInfo, any Error> { try await self.readInfo() }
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

    private func readInfo() async throws -> ToolboxInfo {
        var view = ParserBytes()
        if container == .mp4 {
            view = try await MP4Layout.parserBytes(bytes)
        } else if container == .mp3 || container == .adts {
            // Past any ID3v2 tags: the parser starts at the first frame.
            var at: Int64 = 0
            for _ in 0..<4 {
                let head = try await bytes.readFully(at: at, count: 10)
                let length = AudioContainer.tagLength(head)
                guard length > 0 else { break }
                at += length
                guard at < AudioContainer.tagLimit else { throw Self.unplayable("tags too long") }
            }
            view.shift = container == .mp3 ? try await firstFrame(from: at) : at
        }
        let parser = try StreamParser(fileType: container.fileType)
        var fed: Int64 = 0
        while !parser.isReady {
            guard fed < Self.headerLimit else { throw Self.unplayable("no format in the first \(Self.headerLimit) bytes") }
            let chunk = try await view.read(bytes, at: fed, count: 32 * 1024)
            guard !chunk.isEmpty else { throw Self.unplayable("no audio") }
            try parser.parse(chunk)
            fed += Int64(chunk.count)
        }
        var info = try Self.describe(parser, container: container, view: view, end: view.end(bytes))
        if info.format.frameCount == 0, let end = view.end(bytes) {
            // No count and no bit rate (an ADTS file): an estimate from the first frames' size.
            let head = try await view.read(bytes, at: info.dataOffset, count: 64 * 1024)
            var at = 0, frames = 0
            while let frame = info.container == .adts ? MPEGFrames.adtsFrame(head, at: at) : MPEGFrames.mp3Frame(head, at: at),
                  at + frame.length <= head.count {
                at += frame.length
                frames += 1
            }
            if frames > 0 {
                info.format.frameCount = SongFormat.estimate(
                    Double(end - info.dataOffset) * Double(frames) / Double(at) * Double(info.framesPerPacket)
                )
            }
        }
        // N124: an estimate far from the server's listing (a VBR MP3 without its Xing header, told by its first frame's bit
        // rate) gives way to it. A close one is kept: the listing is in whole seconds.
        if !info.isLengthExact, let listedDuration, listedDuration > 0, abs(info.format.duration - listedDuration) > 1.5 {
            info.format.frameCount = SongFormat.estimate(listedDuration * Double(info.format.sampleRate))
            info.isLengthListed = true
        }
        // The decoder is made once here, so a format it won't take is given back before playing.
        _ = try ToolboxDecoder(info: info)
        lock.withLock { seeker = parser }
        return info
    }

    /// Where the MP3's first whole frame starts, at `start` (after its tags) or past the rest of a frame cut in half, or
    /// other bytes that aren't sound (N124): the parser fed from there would settle on a sync word inside them, and find
    /// nothing. `start` when there's none near.
    private func firstFrame(from start: Int64) async throws -> Int64 {
        var window: [UInt8] = []
        var index = 0
        while window.count < Self.scanSkipLimit {
            let more = try await bytes.read(at: start + Int64(window.count), count: 16 * 1024)
            window += more
            if let found = MPEGFrames.firstFrame(window, from: &index, isEnd: more.isEmpty) { return start + Int64(found) }
            if more.isEmpty { break }
        }
        return start
    }

    /// The song's format and timing from what `parser` has read.
    static func describe(_ parser: StreamParser, container: AudioContainer, view: ParserBytes, end: Int64?) throws -> ToolboxInfo {
        guard var input = parser.value(kAudioFileStreamProperty_DataFormat, AudioStreamBasicDescription()) else {
            throw unplayable("no format")
        }
        let base = input
        let isPCM = input.mFormatID == kAudioFormatLinearPCM
        guard isPCM || decodable.contains(input.mFormatID) else { throw unplayable("format \(code(OSStatus(bitPattern: input.mFormatID)))") }
        var layoutTag: AudioChannelLayoutTag?
        // The richest of the formats listed (HE-AAC's own over its core's), as the system's file reading takes it.
        if let list = parser.data(kAudioFileStreamProperty_FormatList) {
            let items = list.withUnsafeBytes { Array($0.bindMemory(to: AudioFormatListItem.self)) }
            if let richest = items.first(where: { isPCM ? $0.mASBD.mFormatID == kAudioFormatLinearPCM : decodable.contains($0.mASBD.mFormatID) }) {
                input = richest.mASBD
                layoutTag = richest.mChannelLayoutTag
            }
        }
        let channels = Int(input.mChannelsPerFrame)
        guard (1...8).contains(channels), let sampleRate = SongFormat.wholeRate(input.mSampleRate) else {
            throw unplayable("\(channels) channels at \(input.mSampleRate) Hz")
        }
        if isPCM {
            let isFloat = input.mFormatFlags & kAudioFormatFlagIsFloat != 0
            let bits = Int(input.mBitsPerChannel)
            guard input.mFramesPerPacket == 1, input.mBytesPerFrame > 0, input.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                  isFloat ? (bits == 32 || bits == 64) : (8...32).contains(bits),
                  Int(input.mBytesPerFrame) >= channels * ((bits + 7) / 8) else {
                throw unplayable("PCM of \(bits) bits")
            }
        }
        guard input.mFramesPerPacket <= SongFormat.packetFrameLimit else { throw unplayable("\(input.mFramesPerPacket) frames a packet") }
        let cookie = parser.data(kAudioFileStreamProperty_MagicCookieData) ?? []
        let dataOffset = parser.value(kAudioFileStreamProperty_DataOffset, Int64(0)) ?? 0
        // A place or a count no file can have is damage (N124): nothing below can overflow.
        guard (0...SongFormat.frameLimit).contains(dataOffset) else { throw unplayable("audio at \(dataOffset)") }
        let framesPerPacket = Int64(isPCM ? 1 : max(1, input.mFramesPerPacket))
        // The decoder's rate over the parsed packets' (2 for HE-AAC): what the file's frame counts are in.
        let scale = SongFormat.scale(input.mSampleRate, over: base.mSampleRate)
        var priming: Int64 = 0
        var frameCount: Int64 = 0
        var isExact = true
        var view = view
        let packetCount = parser.value(kAudioFileStreamProperty_AudioDataPacketCount, UInt64(0)).map { Int64(clamping: $0) } ?? 0
        let dataBytes = parser.value(kAudioFileStreamProperty_AudioDataByteCount, UInt64(0)).map { Int64(clamping: $0) } ?? 0
        let available = end.map { max(0, $0 - dataOffset) }
        if isPCM {
            let bytesPerFrame = Int64(input.mBytesPerFrame)
            var length = dataBytes > 0 ? dataBytes : (available ?? 0)
            length = min(length, available ?? SongFormat.frameLimit)
            frameCount = length / bytesPerFrame
            // Not past the audio: a WAV's chunks after its data aren't sound.
            view.end = dataOffset + frameCount * bytesPerFrame
        } else if let table = parser.value(kAudioFileStreamProperty_PacketTableInfo, AudioFilePacketTableInfo()),
                  table.mNumberValidFrames > 0 {
            guard table.mNumberValidFrames <= SongFormat.frameLimit else { throw unplayable("\(table.mNumberValidFrames) frames") }
            priming = max(0, Int64(table.mPrimingFrames)) * scale
            frameCount = table.mNumberValidFrames * scale
        } else if packetCount > 0 {
            guard packetCount <= SongFormat.frameLimit / framesPerPacket else { throw unplayable("\(packetCount) packets") }
            frameCount = packetCount * framesPerPacket
        } else {
            // No count in the file (an MP3 without its Xing header): an estimate from its bit rate.
            isExact = false
            let bitRate = parser.value(kAudioFileStreamProperty_BitRate, UInt32(0)) ?? 0
            if bitRate > 0, let available {
                frameCount = SongFormat.estimate(Double(available) * 8 / Double(bitRate) * input.mSampleRate)
            }
        }
        if let tag = parser.data(kAudioFileStreamProperty_ChannelLayout).flatMap({ Self.layoutTag($0, channels: channels) }) {
            layoutTag = tag
        }
        if let tag = layoutTag, AudioChannelLayoutTag_GetNumberOfChannels(tag) != UInt32(channels)
            || tag == kAudioChannelLayoutTag_UseChannelBitmap || tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            layoutTag = nil
        }
        let format = SongFormat(
            sampleRate: sampleRate, channels: channels,
            channelLayout: layoutTag ?? FLACFormat.channelLayout(channels), frameCount: frameCount
        )
        return ToolboxInfo(
            container: container, input: input, cookie: cookie, format: format, bytes: view, dataOffset: dataOffset,
            framesPerPacket: framesPerPacket, bytesPerFrame: isPCM ? Int64(input.mBytesPerFrame) : 0, priming: priming,
            isLengthExact: isExact, preroll: preroll(input.mFormatID), packetCount: container == .mp4 ? packetCount : 0
        )
    }

    /// The formats decoded here besides PCM.
    static let decodable: Set<AudioFormatID> = [
        kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
        kAudioFormatAppleLossless,
    ]

    /// Packets decoded before a seek's, for the decoder's state there to be what playing through gives: an
    /// MP3 or AAC packet draws on the sound (and an MP3's on the bytes) of the ones before it; ALAC's don't.
    static func preroll(_ format: AudioFormatID) -> Int64 {
        switch format {
        case kAudioFormatMPEGLayer3: 4
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: 2
        default: 0
        }
    }

    /// A layout's tag, for one given by its channels' bitmap or descriptions too; nil when it has none.
    static func layoutTag(_ layout: [UInt8], channels: Int) -> AudioChannelLayoutTag? {
        guard layout.count >= MemoryLayout<AudioChannelLayout>.size - MemoryLayout<AudioChannelDescription>.size else { return nil }
        let tag = layout.withUnsafeBytes { $0.load(as: AudioChannelLayoutTag.self) }
        if tag != kAudioChannelLayoutTag_UseChannelBitmap, tag != kAudioChannelLayoutTag_UseChannelDescriptions { return tag }
        var found: AudioChannelLayoutTag = 0
        var size = UInt32(MemoryLayout<AudioChannelLayoutTag>.size)
        let status = layout.withUnsafeBytes {
            AudioFormatGetProperty(kAudioFormatProperty_TagForChannelLayout, UInt32($0.count), $0.baseAddress, &size, &found)
        }
        return status == noErr ? found : nil
    }

    // MARK: Where packets start

    /// Where `packet` starts (a parser offset), exactly; nil when that isn't known without the bytes before it.
    func exactStart(of packet: Int64, info: ToolboxInfo) async throws -> Int64? {
        if packet == 0 { return info.dataOffset }
        if info.isPCM { return info.dataOffset + packet * info.bytesPerFrame }
        guard info.container == .mp3 || info.container == .adts else {
            let found = lock.withLock { seeker?.seek(packet: packet) }
            guard let found, !found.isEstimated else { return nil }
            return info.dataOffset + found.offset
        }
        try await scanFrames(through: packet, info: info)
        return lock.withLock { packet < frameStarts.count ? frameStarts[Int(packet)] : nil }
    }

    /// N94: the last packet at or before `packet` whose start is known exactly (an MP3's or ADTS file's frames read
    /// so far), and that start; the first packet when none is.
    func knownStart(atMost packet: Int64, info: ToolboxInfo) -> (packet: Int64, offset: Int64) {
        guard info.container == .mp3 || info.container == .adts else { return (0, info.dataOffset) }
        return lock.withLock {
            guard !frameStarts.isEmpty else { return (0, info.dataOffset) }
            let index = Int(min(packet, Int64(frameStarts.count - 1)))
            return (Int64(index), frameStarts[index])
        }
    }

    /// N94: whether a seek to `frame` plays at once from bytes already here (else it waits for them).
    func isHere(frame: Int64) async throws -> Bool {
        let info = try await info()
        if bytes.isHere(from: info.bytes.fileOffset(info.dataOffset)) { return true }
        let packet = max(0, (frame + info.priming) / info.framesPerPacket - info.preroll)
        guard let start = try await exactStart(of: packet, info: info) else { return false }
        // Its packet and a little after are here (an MP3's frame and the reservoir's next).
        return bytes.has(info.bytes.fileOffset(start), count: 4096)
    }

    /// The parser's estimate of where `packet` starts (an MP3's header's table, or its bit rate).
    func estimatedStart(of packet: Int64, info: ToolboxInfo) -> Int64 {
        if info.isLengthListed, info.format.frameCount > 0, let end = info.bytes.end(bytes), end > info.dataOffset {
            // The parser's would be by the bit rate that gave the wrong length: by the listed one instead (N124).
            let part = min(1, Double(packet) * Double(info.framesPerPacket) / Double(info.format.frameCount))
            return info.dataOffset + Int64(Double(end - info.dataOffset) * part)
        }
        if let found = lock.withLock({ seeker?.seek(packet: packet) }) { return info.dataOffset + found.offset }
        return info.dataOffset
    }

    /// Reads MP3 (or ADTS) frame headers on from the last one known, over bytes already here only, until `packet`'s
    /// start is known (or the bytes here end, or a damaged stretch stops it).
    private func scanFrames(through packet: Int64, info: ToolboxInfo) async throws {
        var place = lock.withLock { () -> Int64? in
            if scanAt == nil { scanAt = info.dataOffset }
            return hasScanEnded || packet < frameStarts.count ? nil : scanAt
        }
        guard let start = place else { return }
        // N94: a stream whose length isn't known yet (a transcode) is read as far as its bytes are here.
        let knownEnd = info.bytes.end(bytes)
        guard let end = knownEnd ?? bytes.hereThrough(info.bytes.fileOffset(start)).map({ $0 - info.bytes.shift }) else { return }
        var found: [Int64] = []
        var skipped = 0
        var hasEnded = false
        let known = lock.withLock { frameStarts.count }
        scanning: while Int64(known + found.count) <= packet, let at = place, at < end {
            let count = Int(min(64 * 1024, end - at))
            guard bytes.has(info.bytes.fileOffset(at), count: count) else { break }
            let chunk = try await info.bytes.read(bytes, at: at, count: count)
            guard chunk.count == count else { break }
            var index = 0
            let isLast = knownEnd != nil && at + Int64(count) >= end
            let isADTS = info.container == .adts
            let headerLength = isADTS ? 7 : 4
            func frameAt(_ buffer: UnsafeBufferPointer<UInt8>, _ at: Int) -> MPEGFrames.Frame? {
                isADTS ? MPEGFrames.adtsFrame(buffer, at: at) : MPEGFrames.mp3Frame(buffer, at: at)
            }
            let step: Int? = chunk.withUnsafeBufferPointer { buffer -> Int? in
                while index + headerLength <= buffer.count {
                    guard let frame = frameAt(buffer, index) else {
                        index += 1
                        skipped += 1
                        if skipped > Self.scanSkipLimit { return nil }
                        continue
                    }
                    let next = index + frame.length
                    if next + headerLength <= buffer.count {
                        // A frame counts when another follows it (a sync word in the sound would not).
                        guard let after = frameAt(buffer, next), after.sampleRate == frame.sampleRate else {
                            index += 1
                            skipped += 1
                            if skipped > Self.scanSkipLimit { return nil }
                            continue
                        }
                    } else if !(isLast && next <= buffer.count) {
                        break   // Its end is in the next chunk: read on from it.
                    }
                    found.append(at + Int64(index))
                    skipped = 0
                    index = next
                }
                return index
            }
            guard let step else {
                hasEnded = true
                break scanning
            }
            if isLast, step + headerLength > count {
                hasEnded = true
                place = at + Int64(step)
                break
            }
            guard step > 0 else { break }
            place = at + Int64(step)
        }
        let reached = place
        lock.withLock {
            // Another scan got here first: keep its.
            guard scanAt == start, frameStarts.count == known else { return }
            frameStarts += found
            scanAt = reached
            if hasEnded { hasScanEnded = true }
        }
    }
}

/// AudioToolbox's decoder for one run: packets in, the engine's floats out.
final class ToolboxDecoder {
    /// The most samples decoded in one call.
    static let sampleLimit = 16 << 20

    private var converter: AudioConverterRef?
    let channels: Int

    convenience init(info: ToolboxInfo) throws {
        try self.init(input: info.input, cookie: info.cookie, channels: info.format.channels, sampleRate: info.format.sampleRate)
    }

    /// A decoder from `input` (with its `cookie`, if any) to `channels` of 32-bit floats at `sampleRate`.
    init(input: AudioStreamBasicDescription, cookie: [UInt8], channels: Int, sampleRate: Int) throws {
        var input = input
        self.channels = channels
        var output = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0
        )
        var made: AudioConverterRef?
        let status = AudioConverterNew(&input, &output, &made)
        guard status == noErr, let made else { throw ToolboxSong.unplayable("no decoder (\(ToolboxSong.code(status)))") }
        converter = made
        if !cookie.isEmpty {
            let set = cookie.withUnsafeBytes {
                AudioConverterSetProperty(made, kAudioConverterDecompressionMagicCookie, UInt32($0.count), $0.baseAddress!)
            }
            guard set == noErr else { throw ToolboxSong.unplayable("the decoder refused the file's setup (\(ToolboxSong.code(set)))") }
        }
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
    }

    func reset() {
        if let converter { AudioConverterReset(converter) }
    }

    /// Up to `capacity` frames, asking `feeder` for input: none when it has nothing for now, or the decoder has
    /// ended (`feeder.hasSaidEnd`).
    func decode(capacity: Int, feeder: ToolboxFeeder) throws -> [Float] {
        let decoded = decodeToDamage(capacity: capacity, feeder: feeder)
        if let trouble = decoded.trouble { throw trouble }
        return decoded.samples
    }

    /// The same, giving what came out before a packet the decoder refused along with the refusal (N124).
    func decodeToDamage(capacity: Int, feeder: ToolboxFeeder) -> (samples: [Float], trouble: PlayTrouble?) {
        guard let converter else { return ([], nil) }
        // Thousands of tiny packets (damage) would ask for gigabytes: the rest comes with the next calls.
        let capacity = min(capacity, Self.sampleLimit / channels)
        var out = [Float](repeating: 0, count: capacity * channels)
        var frames = UInt32(capacity)
        let status = out.withUnsafeMutableBytes { raw -> OSStatus in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            )
            return AudioConverterFillComplexBuffer(
                converter, feedDecoder, Unmanaged.passUnretained(feeder).toOpaque(), &frames, &list, nil
            )
        }
        out.removeLast((capacity - min(capacity, Int(frames))) * channels)
        guard status == noErr || status == ToolboxFeeder.hungry else {
            return (out, ToolboxSong.unplayable("the decoder stopped (\(ToolboxSong.code(status)))"))
        }
        return (out, nil)
    }
}

/// What the decoder is fed from: the parser's packets, handed over in one go, kept alive until it asks again.
final class ToolboxFeeder {
    /// The decoder's input ran dry for now: more bytes are to be parsed.
    static let hungry: OSStatus = 0x6D6F7265   // 'more'

    let parser: PacketHolder
    let bytesPerFrame: Int
    var isInputEnded = false
    /// The decoder was told the input has ended.
    private(set) var hasSaidEnd = false
    private var handed: UnsafeMutableRawPointer?
    private var handedDescriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?
    /// How many packets the last handing held, and how many were handed before it, since `reset`.
    private var handedCount = 0
    private var countBefore = 0

    init(parser: PacketHolder, bytesPerFrame: Int) {
        self.parser = parser
        self.bytesPerFrame = bytesPerFrame
    }

    deinit {
        release()
    }

    func release() {
        handed?.deallocate()
        handed = nil
        handedDescriptions?.deallocate()
        handedDescriptions = nil
    }

    func reset() {
        release()
        isInputEnded = false
        hasSaidEnd = false
        handedCount = 0
        countBefore = 0
    }

    /// N124: the decoder refused a packet handed to it last, the one whose sound starts at or after `frame` (counted from
    /// the first packet since `reset`): the packets after it go back to the parser's, to be handed again. Returns the
    /// refused packet's number.
    func takeBack(refusedAt frame: Int64, framesPerPacket: Int64) -> Int64 {
        let packet = (frame + framesPerPacket - 1) / framesPerPacket
        let index = max(0, min(Int(packet) - countBefore, max(0, handedCount - 1)))
        let refused = countBefore + index
        if let handed, let handedDescriptions, index + 1 < handedCount {
            let kept = UnsafeBufferPointer(start: handedDescriptions + index + 1, count: handedCount - index - 1)
            let from = kept[0].mStartOffset
            let last = kept[kept.count - 1]
            let bytes = UnsafeRawBufferPointer(
                start: handed + Int(from), count: Int(last.mStartOffset - from) + Int(last.mDataByteSize)
            )
            let moved = Int64(bytes.count)
            parser.packetBytes.insert(contentsOf: bytes, at: 0)
            parser.descriptions = kept.map {
                var description = $0
                description.mStartOffset -= from
                return description
            } + parser.descriptions.map {
                var description = $0
                description.mStartOffset += moved
                return description
            }
            parser.packetCount += kept.count
        }
        release()
        countBefore = refused + 1
        handedCount = 0
        hasSaidEnd = false
        return Int64(refused)
    }

    fileprivate func feed(
        _ count: UnsafeMutablePointer<UInt32>, _ list: UnsafeMutablePointer<AudioBufferList>,
        _ descriptions: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?
    ) -> OSStatus {
        release()
        // PCM goes in whole frames; a part of one waits for the rest.
        let pending = parser.descriptions.isEmpty
            ? parser.packetBytes.count / max(1, bytesPerFrame) * max(1, bytesPerFrame)
            : parser.packetBytes.count
        guard pending > 0 else {
            count.pointee = 0
            list.pointee.mBuffers.mDataByteSize = 0
            list.pointee.mBuffers.mData = nil
            if isInputEnded {
                hasSaidEnd = true
                return noErr
            }
            return Self.hungry
        }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: pending, alignment: 16)
        parser.packetBytes.withUnsafeBytes { memory.copyMemory(from: $0.baseAddress!, byteCount: pending) }
        handed = memory
        list.pointee.mNumberBuffers = 1
        list.pointee.mBuffers.mData = memory
        list.pointee.mBuffers.mDataByteSize = UInt32(pending)
        if parser.descriptions.isEmpty {
            count.pointee = UInt32(pending / max(1, bytesPerFrame))
            descriptions?.pointee = nil
            parser.packetBytes.removeFirst(pending)
            return noErr
        } else {
            let made = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: parser.descriptions.count)
            made.initialize(from: parser.descriptions, count: parser.descriptions.count)
            handedDescriptions = made
            countBefore += handedCount
            handedCount = parser.descriptions.count
            count.pointee = UInt32(parser.descriptions.count)
            descriptions?.pointee = made
        }
        parser.dropPackets()
        return noErr
    }
}

private func feedDecoder(
    _ converter: AudioConverterRef, _ count: UnsafeMutablePointer<UInt32>, _ list: UnsafeMutablePointer<AudioBufferList>,
    _ descriptions: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?, _ client: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let client else { return ToolboxFeeder.hungry }
    return Unmanaged<ToolboxFeeder>.fromOpaque(client).takeUnretainedValue().feed(count, list, descriptions)
}

/// Reads one `ToolboxSong` from a place on, as interleaved floats. One run's own.
final class ToolboxReader: SongReader {
    let song: ToolboxSong
    let info: ToolboxInfo
    private let parser: StreamParser
    private let decoder: ToolboxDecoder
    private let feeder: ToolboxFeeder
    /// The parser's offset of the next byte fed.
    private var feedAt: Int64 = 0
    private var isDiscontinuous = false
    /// The decoded frame (counting the encoder's delay) of the decoder's next output.
    private var nextRaw: Int64 = 0
    /// Song frames before this are decoded and dropped (a seek's preroll, the encoder's delay).
    private var dropBefore: Int64 = 0
    /// The frame numbers are exact (not after an estimated seek): the song's end is cut at its length.
    private var isPlaced = true
    private var hasEnded = false
    /// The decoded frame of the first packet after the last seek: what the feeder counts from.
    private var rawStart: Int64 = 0
    /// The packet the parser cuts next after the last seek (`ToolboxInfo.packetCount`).
    private var cutFrom: Int64 = 0
    /// The decoder refused a packet (N124): silence takes its place and the song goes on after it.
    private var refusal: PlayTrouble?
    /// Frames of such silence since the last sound.
    private var refusedFrames: Int64 = 0
    /// Why a packet was last refused in this run.
    private var lastRefusal: PlayTrouble?
    /// Some sound has been read in this run, which began at the song's first frame (`ToolboxSong.noAudio`).
    private var hasSound = false
    private var startsAtTop = true

    /// The longest damage played as silence before the song counts as unreadable from there.
    static let refusedSeconds: Int64 = 3

    /// How much is decoded at a time, in frames.
    static let pieceFrames = 4096

    var format: SongFormat { info.format }
    /// The frames read are numbered exactly (no estimated seek in this run).
    var isExact: Bool { isPlaced }

    init(song: ToolboxSong, info: ToolboxInfo) throws {
        self.song = song
        self.info = info
        parser = try StreamParser(fileType: info.container.fileType)
        parser.keepsPackets = true
        decoder = try ToolboxDecoder(info: info)
        feeder = ToolboxFeeder(parser: parser, bytesPerFrame: Int(info.bytesPerFrame))
    }

    /// The file's head, up to its first packet, so the parser knows the format before any seek.
    func readHeader() async throws {
        defer { parser.countAnew() }
        // PCM needs no parser past its format: its bytes are its frames.
        if info.isPCM { feedAt = info.dataOffset }
        while feedAt < info.dataOffset {
            let chunk = try await info.bytes.read(song.bytes, at: feedAt, count: Int(min(64 * 1024, info.dataOffset - feedAt)))
            guard !chunk.isEmpty else { throw PlayTrouble(message: "The file is cut short") }
            try parser.parse(chunk)
            feedAt += Int64(chunk.count)
        }
        parser.dropPackets()
    }

    /// The next `read` starts at `frame`: exactly where the packets there can be found without the bytes before
    /// them being fetched, else from the parser's estimate.
    func seek(to frame: Int64) async throws {
        let frame = max(0, frame)
        let raw = frame + info.priming
        let packet = raw / info.framesPerPacket
        let first = max(0, packet - info.preroll)
        var startPacket = first
        var offset = try await song.exactStart(of: first, info: info)
        isPlaced = offset != nil
        if offset == nil, song.waitsForExactPlace {
            // N94: from the last place known, decoding on (and dropping) as the bytes arrive.
            let known = song.knownStart(atMost: first, info: info)
            startPacket = known.packet
            offset = known.offset
            isPlaced = true
        } else if offset == nil {
            startPacket = packet
            offset = song.estimatedStart(of: packet, info: info)
        }
        guard let offset else { return }
        let isInPlace = offset == feedAt && parser.packetBytes.isEmpty && nextRaw == startPacket * info.framesPerPacket
            && !hasEnded && startPacket == 0
        if !isInPlace {
            if !info.isPCM { _ = parser.seek(packet: startPacket) }
            parser.dropPackets()
            decoder.reset()
            feeder.reset()
            feedAt = offset
            isDiscontinuous = true
            parser.countAnew()
        }
        nextRaw = startPacket * info.framesPerPacket
        rawStart = nextRaw
        cutFrom = startPacket
        dropBefore = frame
        hasEnded = false
        refusal = nil
        lastRefusal = nil
        refusedFrames = 0
        hasSound = false
        startsAtTop = frame == 0
    }

    func read() async throws -> PCMPiece? {
        let piece = try await nextPiece()
        // A transcode's reader sees to it itself (a stream asked for from a later time has a first frame too).
        if piece == nil, startsAtTop, !hasSound, !song.waitsForExactPlace { throw ToolboxSong.noAudio }
        return piece
    }

    /// Every packet the file lists has been cut (N124): what follows isn't sound, and the parser may refuse it.
    private var hasCutEverything: Bool { info.packetCount > 0 && cutFrom + parser.cutCount >= info.packetCount }

    private func nextPiece() async throws -> PCMPiece? {
        let frameCount = info.format.frameCount
        let pendingWanted = Self.pieceFrames
        while true {
            try Task.checkCancellation()
            if hasEnded { return nil }
            if isPlaced, info.isLengthExact, nextRaw - info.priming >= frameCount { return nil }
            let pendingFrames = parser.descriptions.isEmpty
                ? parser.packetBytes.count / max(1, Int(info.bytesPerFrame))
                : parser.descriptions.count * Int(info.framesPerPacket)
            if let trouble = refusal {
                refusal = nil
                lastRefusal = trouble
                // From the refused packet's place on; what the decoder held of the ones before it is lost with it.
                let refused = feeder.takeBack(refusedAt: nextRaw - rawStart, framesPerPacket: info.framesPerPacket)
                decoder.reset()
                let count = max(0, rawStart + (refused + 1) * info.framesPerPacket - nextRaw)
                refusedFrames += count
                guard refusedFrames <= Self.refusedSeconds * Int64(info.format.sampleRate) else { throw trouble }
                let silence = [Float](repeating: 0, count: Int(count) * info.format.channels)
                if let piece = piece(of: silence, frames: Int(count)) { return piece }
                continue
            }
            if !feeder.isInputEnded, pendingFrames < pendingWanted {
                if hasCutEverything {
                    feeder.isInputEnded = true
                    continue
                }
                let chunk = try await info.bytes.read(song.bytes, at: feedAt, count: 64 * 1024)
                if chunk.isEmpty {
                    feeder.isInputEnded = true
                } else {
                    if info.isPCM {
                        parser.packetBytes += chunk
                    } else {
                        do {
                            try parser.parse(chunk, discontinuous: isDiscontinuous)
                        } catch {
                            guard hasCutEverything else { throw error }
                        }
                    }
                    isDiscontinuous = false
                    feedAt += Int64(chunk.count)
                }
                continue
            }
            // Room for everything parsed, so nothing waits in the decoder while more bytes are fetched.
            let capacity = max(Self.pieceFrames, pendingFrames + 2 * Int(info.framesPerPacket))
            let (samples, trouble) = decoder.decodeToDamage(capacity: capacity, feeder: feeder)
            if let trouble {
                guard !info.isPCM else { throw trouble }
                refusal = trouble
            }
            let count = samples.count / info.format.channels
            if count == 0 {
                if trouble == nil, feeder.hasSaidEnd {
                    // After a refused packet, with much of the song still to come (an MP3 that goes on at another rate, which
                    // the parser then cuts no more of): not an end.
                    if let lastRefusal,
                       frameCount - (nextRaw - info.priming) > Self.refusedSeconds * Int64(info.format.sampleRate) { throw lastRefusal }
                    hasEnded = true
                    return nil
                }
                continue
            }
            hasSound = true
            refusedFrames = 0
            if let piece = piece(of: samples, frames: count) { return piece }
        }
    }

    /// The next `count` decoded frames as the song's: without what comes before the place asked for, or after its end.
    private func piece(of samples: [Float], frames count: Int) -> PCMPiece? {
        let first = nextRaw - info.priming
        nextRaw += Int64(count)
        var from = 0
        if first < dropBefore { from = Int(min(Int64(count), dropBefore - first)) }
        var to = count
        if isPlaced, info.isLengthExact { to = Int(max(0, min(Int64(count), info.format.frameCount - first))) }
        guard to > from else { return nil }
        let channels = info.format.channels
        let piece = from == 0 && to == count ? samples : Array(samples[from * channels..<to * channels])
        return PCMPiece(frame: first + Int64(from), count: to - from, samples: piece)
    }
}
