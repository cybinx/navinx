import AudioToolbox
import Foundation

/// N99 (D384): a downloaded fragmented MPEG-4 (`moof` boxes, `mvex` in its `moov`), read through AudioToolbox's file
/// reading (`AudioFile`), which reads every fragment's description at the open (the file is here, so that's quick)
/// and gives the packet count, the packet table (the encoder's delay and padding: gapless) and each packet's place.
/// The packets go to the same decoder `ToolboxSong` uses (`ToolboxDecoder`): an exact length and exact seeks, as any
/// other downloaded M4A. Besides AAC, HE-AAC and ALAC it takes FLAC in MPEG-4 (`fLaC`), which is what such files
/// usually hold (every one of `api`'s). Files only: a stream would need every fragment before its first sound, so a
/// streamed one is the server's transcode (D383).
final class FragmentedFileSong: SongDecoder, @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var opening: Task<FragmentedFile, any Error>?

    init(url: URL) {
        self.url = url
    }

    func open() async throws -> SongFormat {
        try await file().format
    }

    func makeReader() async throws -> any SongReader {
        try FragmentedFileReader(file: try await file())
    }

    /// The file, opened once and shared by every run (a start, each seek, a join). A failure isn't kept.
    func file() async throws -> FragmentedFile {
        let task = lock.withLock { () -> Task<FragmentedFile, any Error> in
            if let opening { return opening }
            let task = Task<FragmentedFile, any Error> { [url] in try FragmentedFile(url: url) }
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
}

/// One fragmented MPEG-4 file opened by `AudioFile`, and what it says about itself. Its reads go one at a time.
final class FragmentedFile: @unchecked Sendable {
    private let lock = NSLock()
    private var id: AudioFileID?
    /// What the decoder takes in (for HE-AAC, the format with its doubled rate, not the core's).
    let input: AudioStreamBasicDescription
    let cookie: [UInt8]
    let format: SongFormat
    /// Song frames per packet.
    let framesPerPacket: Int64
    let packetCount: Int64
    /// Frames decoded before the song's first (the encoder's delay): dropped.
    let priming: Int64
    /// Packets decoded and dropped before a seek's (`ToolboxSong.preroll`).
    let preroll: Int64
    /// The largest packet's bytes.
    let packetSizeLimit: Int

    init(url: URL) throws {
        var opened: AudioFileID?
        let status = AudioFileOpenURL(url as CFURL, .readPermission, AudioContainer.mp4.fileType, &opened)
        guard status == noErr, let opened else {
            throw ToolboxSong.unplayable("a fragmented MP4 that didn't open (\(ToolboxSong.code(status)))")
        }
        id = opened
        func value<Value>(_ property: AudioFilePropertyID, _ empty: Value) -> Value? {
            var value = empty
            var size = UInt32(MemoryLayout<Value>.size)
            return AudioFileGetProperty(opened, property, &size, &value) == noErr ? value : nil
        }
        func data(_ property: AudioFilePropertyID) -> [UInt8]? {
            var size: UInt32 = 0
            var isWritable: UInt32 = 0
            guard AudioFileGetPropertyInfo(opened, property, &size, &isWritable) == noErr, size > 0 else { return nil }
            var out = [UInt8](repeating: 0, count: Int(size))
            let status = out.withUnsafeMutableBytes { AudioFileGetProperty(opened, property, &size, $0.baseAddress!) }
            return status == noErr ? Array(out.prefix(Int(size))) : nil
        }
        guard var input = value(kAudioFilePropertyDataFormat, AudioStreamBasicDescription()) else {
            AudioFileClose(opened)
            throw ToolboxSong.unplayable("no format")
        }
        let base = input
        var layoutTag: AudioChannelLayoutTag?
        // The richest of the formats listed (HE-AAC's own over its core's), as `ToolboxSong` takes it.
        if let list = data(kAudioFilePropertyFormatList) {
            let items = list.withUnsafeBytes { Array($0.bindMemory(to: AudioFormatListItem.self)) }
            if let richest = items.first(where: { Self.decodable.contains($0.mASBD.mFormatID) }) {
                input = richest.mASBD
                layoutTag = richest.mChannelLayoutTag
            }
        }
        let channels = Int(input.mChannelsPerFrame)
        let sampleRate = SongFormat.wholeRate(input.mSampleRate)
        let packets = value(kAudioFilePropertyAudioDataPacketCount, UInt64(0)).map { Int64(clamping: $0) } ?? 0
        let cookie = data(kAudioFilePropertyMagicCookieData) ?? []
        let limit = value(kAudioFilePropertyPacketSizeUpperBound, UInt32(0)) ?? 0
        let blocks = input.mFormatID == kAudioFormatFLAC ? Self.flacBlocks(cookie) : nil
        let reason: String? = if !Self.decodable.contains(input.mFormatID) {
            "format \(ToolboxSong.code(OSStatus(bitPattern: input.mFormatID)))"
        } else if !(1...8).contains(channels) || sampleRate == nil {
            "\(channels) channels at \(input.mSampleRate) Hz"
        } else if packets <= 0 {
            "no audio"
        } else if input.mFramesPerPacket > SongFormat.packetFrameLimit
            || packets > SongFormat.frameLimit / Int64(max(1, input.mFramesPerPacket)) || limit > Self.packetLimit {
            // N124: what no file has is damage; the arithmetic and the buffers below count on it.
            "\(packets) packets of \(input.mFramesPerPacket) frames, up to \(limit) bytes"
        } else if input.mFormatID == kAudioFormatFLAC, blocks.map({ $0.size != Int64(input.mFramesPerPacket) }) ?? true {
            // A packet's place is found by arithmetic: every FLAC frame but the last must be the same length.
            "a FLAC in MP4 without one block size"
        } else {
            nil
        }
        guard reason == nil, let sampleRate else {
            AudioFileClose(opened)
            throw ToolboxSong.unplayable(reason ?? "no format")
        }
        framesPerPacket = Int64(max(1, input.mFramesPerPacket))
        // The decoder's rate over the file's packets' (2 for HE-AAC): what the file's frame counts are in.
        let scale = SongFormat.scale(input.mSampleRate, over: base.mSampleRate)
        var priming: Int64 = 0
        var frameCount = packets * framesPerPacket
        if let table = value(kAudioFilePropertyPacketTableInfo, AudioFilePacketTableInfo()), table.mNumberValidFrames > 0 {
            priming = max(0, Int64(table.mPrimingFrames)) * scale
            frameCount = min(table.mNumberValidFrames, SongFormat.frameLimit) * scale
        } else if let total = blocks?.total, total > 0, total <= frameCount {
            // FLAC's own count (its STREAMINFO): the last packet is shorter than the rest, which the file's reading
            // counts as a whole one.
            frameCount = total
        }
        if let tag = data(kAudioFilePropertyChannelLayout).flatMap({ ToolboxSong.layoutTag($0, channels: channels) }) {
            layoutTag = tag
        }
        if let tag = layoutTag, AudioChannelLayoutTag_GetNumberOfChannels(tag) != UInt32(channels)
            || tag == kAudioChannelLayoutTag_UseChannelBitmap || tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            layoutTag = nil
        }
        self.input = input
        self.cookie = cookie
        format = SongFormat(
            sampleRate: sampleRate, channels: channels,
            channelLayout: layoutTag ?? FLACFormat.channelLayout(channels), frameCount: frameCount
        )
        packetCount = packets
        self.priming = priming
        preroll = ToolboxSong.preroll(input.mFormatID)
        packetSizeLimit = Int(max(limit, 1024))
        // The decoder is made once here, so a format it won't take goes back before playing.
        do {
            _ = try makeDecoder()
        } catch {
            AudioFileClose(opened)
            id = nil
            throw error
        }
    }

    deinit {
        if let id { AudioFileClose(id) }
    }

    /// The largest packet taken (a second of 8 channels at 192 kHz and 32 bits, uncompressed, is 6 MB).
    static let packetLimit: UInt32 = 8 << 20
    /// What this reads: `ToolboxSong`'s formats, and FLAC.
    static let decodable = ToolboxSong.decodable.union([kAudioFormatFLAC])

    /// A FLAC's block size (when every block but the last has one) and its frame count (0: not given), from its
    /// STREAMINFO in the MP4's `dfLa` (the cookie: the box itself, or its metadata blocks).
    static func flacBlocks(_ cookie: [UInt8]) -> (size: Int64, total: Int64)? {
        var at = 0
        if cookie.count >= 12, String(decoding: cookie[4..<8], as: UTF8.self) == "dfLa" {
            at = 12
        } else if cookie.count >= 4, String(decoding: cookie[0..<4], as: UTF8.self) == "fLaC" {
            at = 4
        }
        // The first metadata block: STREAMINFO (type 0), 34 bytes.
        guard cookie.count >= at + 4 + 34, cookie[at] & 0x7F == 0 else { return nil }
        let info = Array(cookie[(at + 4)..<(at + 4 + 34)])
        let smallest = Int64(info[0]) << 8 | Int64(info[1])
        let largest = Int64(info[2]) << 8 | Int64(info[3])
        guard smallest == largest, smallest > 0 else { return nil }
        let total = info[14..<18].reduce(Int64(info[13] & 0x0F)) { $0 << 8 | Int64($1) }
        return (largest, total)
    }

    func makeDecoder() throws -> ToolboxDecoder {
        try ToolboxDecoder(input: input, cookie: cookie, channels: format.channels, sampleRate: format.sampleRate)
    }

    /// Up to `count` packets from `packet` on, added to `holder`: how many were read (0 at the end).
    func read(from packet: Int64, count: Int, into holder: PacketHolder) throws -> Int {
        let count = Int(min(Int64(count), packetCount - packet))
        guard count > 0 else { return 0 }
        var descriptions = [AudioStreamPacketDescription](repeating: AudioStreamPacketDescription(), count: count)
        var buffer = [UInt8](repeating: 0, count: count * packetSizeLimit)
        var byteCount = UInt32(buffer.count)
        var read = UInt32(count)
        let status = lock.withLock { () -> OSStatus in
            guard let id else { return kAudioFileNotOpenError }
            return AudioFileReadPacketData(id, false, &byteCount, &descriptions, packet, &read, &buffer)
        }
        guard status == noErr || status == kAudioFileEndOfFileError else {
            throw ToolboxSong.unplayable("the file's packets didn't read (\(ToolboxSong.code(status)))")
        }
        guard read > 0 || status == kAudioFileEndOfFileError else { throw PlayTrouble(message: "The file is cut short") }
        let base = Int64(holder.packetBytes.count)
        // N124: a fragment damaged to point past the file gives packets without bytes. The song goes as far as the first
        // of them (kept, they'd be waited on for ever).
        let given = Int64(min(Int(byteCount), buffer.count))
        let kept = descriptions.prefix(Int(read)).prefix {
            $0.mDataByteSize > 0 && $0.mStartOffset >= 0 && $0.mStartOffset <= given - Int64($0.mDataByteSize)
        }
        guard !kept.isEmpty else { return 0 }
        holder.packetBytes.append(contentsOf: buffer.prefix(Int(given)))
        for var description in kept {
            description.mStartOffset += base
            holder.descriptions.append(description)
        }
        holder.packetCount += kept.count
        return kept.count
    }
}

/// Reads one `FragmentedFileSong` from a place on, as interleaved floats. One run's own.
final class FragmentedFileReader: SongReader {
    let file: FragmentedFile
    private let holder = PacketHolder()
    private let decoder: ToolboxDecoder
    private let feeder: ToolboxFeeder
    /// The next packet read from the file.
    private var nextPacket: Int64 = 0
    /// The decoded frame (counting the encoder's delay) of the decoder's next output.
    private var nextRaw: Int64 = 0
    /// Song frames before this are decoded and dropped (a seek's preroll, the encoder's delay).
    private var dropBefore: Int64 = 0
    private var hasEnded = false
    /// This run began at the song's first frame, and has read some (`ToolboxSong.noAudio`, N124).
    private var startsAtTop = true
    private var hasSound = false

    /// Packets read from the file at a time.
    static let packetsAtATime = 32

    var format: SongFormat { file.format }

    init(file: FragmentedFile) throws {
        self.file = file
        decoder = try file.makeDecoder()
        feeder = ToolboxFeeder(parser: holder, bytesPerFrame: 0)
    }

    /// Exact: every packet's place is in the file's description.
    func seek(to frame: Int64) async throws {
        let frame = max(0, frame)
        let packet = (frame + file.priming) / file.framesPerPacket
        let first = max(0, packet - file.preroll)
        holder.dropPackets()
        decoder.reset()
        feeder.reset()
        nextPacket = first
        nextRaw = first * file.framesPerPacket
        dropBefore = frame
        hasEnded = false
        startsAtTop = frame == 0
        hasSound = false
    }

    func read() async throws -> PCMPiece? {
        let piece = try await nextPiece()
        if piece == nil, startsAtTop, !hasSound { throw ToolboxSong.noAudio }
        return piece
    }

    private func nextPiece() async throws -> PCMPiece? {
        let frameCount = file.format.frameCount
        let channels = file.format.channels
        while true {
            try Task.checkCancellation()
            if hasEnded || nextRaw - file.priming >= frameCount { return nil }
            let pendingFrames = holder.descriptions.count * Int(file.framesPerPacket)
            if !feeder.isInputEnded, pendingFrames < ToolboxReader.pieceFrames {
                let read = try file.read(from: nextPacket, count: Self.packetsAtATime, into: holder)
                if read == 0 { feeder.isInputEnded = true } else { nextPacket += Int64(read) }
                continue
            }
            let capacity = max(ToolboxReader.pieceFrames, pendingFrames + 2 * Int(file.framesPerPacket))
            let samples = try decoder.decode(capacity: capacity, feeder: feeder)
            let count = samples.count / channels
            if count == 0 {
                if feeder.hasSaidEnd {
                    hasEnded = true
                    return nil
                }
                continue
            }
            hasSound = true
            let first = nextRaw - file.priming
            nextRaw += Int64(count)
            let from = first < dropBefore ? Int(min(Int64(count), dropBefore - first)) : 0
            let to = Int(max(0, min(Int64(count), frameCount - first)))
            guard to > from else { continue }
            let piece = from == 0 && to == count ? samples : Array(samples[from * channels..<to * channels])
            return PCMPiece(frame: first + Int64(from), count: to - from, samples: piece)
        }
    }
}
