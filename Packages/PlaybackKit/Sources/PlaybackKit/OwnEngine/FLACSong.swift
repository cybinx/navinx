import Foundation

/// One FLAC song for Navinx's own engine (N87): its bytes, what it says about itself, and every frame
/// start learned so far (from its SEEKTABLE, from frames decoded, from seeks), which is what a seek
/// searches. Shared by the runs that read it (a start, then each seek); each run has its own `FLACReader`.
/// The own engine's `SongDecoder` for FLAC (N91).
final class FLACSong: SongDecoder, @unchecked Sendable {
    let bytes: SongBytes
    private let lock = NSLock()
    private var anchors: [FLACAnchor] = []
    private var opening: Task<FLACStreamInfo, any Error>?
    /// How many places the last `locate` looked at (tests).
    private(set) var lastProbes = 0

    /// The most places a seek looks at before it settles for the nearest frame start it knows.
    static let probeLimit = 12
    /// How far past a guess a frame start is looked for (a damaged stretch, zero-filled say, has none).
    static let searchWindow = 4 << 20

    init(bytes: SongBytes) {
        self.bytes = bytes
    }

    func open() async throws -> SongFormat {
        try await streamInfo().format
    }

    func makeReader() async throws -> any SongReader {
        FLACReader(song: self, info: try await streamInfo())
    }

    /// STREAMINFO and the seek table, read once. A failure isn't kept: the next call reads again.
    func streamInfo() async throws -> FLACStreamInfo {
        let task = lock.withLock { () -> Task<FLACStreamInfo, any Error> in
            if let opening { return opening }
            let bytes = self.bytes
            let task = Task<FLACStreamInfo, any Error> {
                var info = try await FLACFormat.readInfo { offset, count in
                    let part = try await bytes.readFully(at: offset, count: count)
                    guard part.count == count else { throw FLACTrouble.cutShort }
                    return part
                }
                if info.minBlock != info.maxBlock {
                    // The first frame says how long every one is (N124), where it can be read.
                    let first = try await bytes.readFully(at: info.audioOffset, count: 16)
                    let found = first.withUnsafeBufferPointer { buffer in
                        buffer.baseAddress.map { FLACFormat.parseHeader($0, buffer.count, info: info) }
                    }
                    if case .header(let header)? = found { info.fixedBlock = header.blockSize }
                }
                return info
            }
            opening = task
            return task
        }
        do {
            let info = try await task.value
            lock.withLock {
                if anchors.isEmpty {
                    let points = info.seekPoints.filter {
                        $0.sample > 0 && (info.totalSamples == 0 || $0.sample < info.totalSamples) && $0.offset > info.audioOffset
                    }
                    anchors = ([FLACAnchor(sample: 0, offset: info.audioOffset)] + points).sorted { $0.sample < $1.sample }
                }
            }
            return info
        } catch {
            lock.withLock { if opening == task { opening = nil } }
            throw error
        }
    }

    /// A frame known to start at `offset` with `sample` first.
    func note(_ anchor: FLACAnchor) {
        lock.withLock {
            if let last = anchors.last, last.sample < anchor.sample {
                anchors.append(anchor)
                return
            }
            var low = 0, high = anchors.count
            while low < high {
                let middle = (low + high) / 2
                if anchors[middle].sample < anchor.sample { low = middle + 1 } else { high = middle }
            }
            if low < anchors.count, anchors[low].sample == anchor.sample {
                anchors[low].offset = anchor.offset
            } else {
                anchors.insert(anchor, at: low)
            }
        }
    }

    private func around(_ target: Int64, start: Int64) -> (low: FLACAnchor, high: FLACAnchor?) {
        lock.withLock {
            guard !anchors.isEmpty else { return (FLACAnchor(sample: 0, offset: start), nil) }
            var low = 0, high = anchors.count
            while low < high {
                let middle = (low + high) / 2
                if anchors[middle].sample <= target { low = middle + 1 } else { high = middle }
            }
            return (anchors[max(0, low - 1)], low < anchors.count ? anchors[low] : nil)
        }
    }

    /// A frame start at or shortly before `target`, to decode from. Known frame starts on both sides bound
    /// the search; between them it guesses by straight line, reads a frame there (its sample number says
    /// where that really is), and narrows. A guess whose bytes are already fetched costs no request; one
    /// that isn't becomes the request the song then plays from. It looks at no more than `probeLimit`
    /// places, each within `searchWindow` bytes, so a damaged file can't keep it looking.
    func locate(_ target: Int64) async throws -> FLACAnchor {
        let info = try await streamInfo()
        var probes = 0
        defer { lock.withLock { lastProbes = probes } }
        let found = around(target, start: info.audioOffset)
        guard let fileEnd = bytes.totalLength, info.totalSamples > 0, fileEnd > info.audioOffset else { return found.low }
        let bytesPerSample = max(0.01, Double(fileEnd - info.audioOffset) / Double(info.totalSamples))
        // Near enough to decode forward from and drop: about 0.3 s, or, when that's more, as many bytes as
        // the connection brings in a tenth of a second.
        let near = max(Int64(info.sampleRate) * 3 / 10, Int64(Double(bytes.nearBytes) / bytesPerSample))
        var low = found.low
        var high = found.high ?? FLACAnchor(sample: info.totalSamples, offset: fileEnd)
        let reader = FLACFrameReader(info: info)
        while probes < Self.probeLimit {
            if target - low.sample <= near { return low }
            let span = high.sample - low.sample
            guard span > 0, high.offset > low.offset else { return low }
            let margin = min(near * 6 / 10, max(Int64(info.sampleRate) / 5, span / 20))
            let aim = target - margin
            let guess = low.offset + Int64(Double(aim - low.sample) / Double(span) * Double(high.offset - low.offset))
            if guess <= low.offset + 16 || guess >= high.offset { return low }
            probes += 1
            guard let frame = try await firstFrame(from: guess, before: high.offset, reader: reader),
                  frame.sample < high.sample else {
                // Nothing starts between the guess and `high`: look lower.
                high = FLACAnchor(sample: high.sample, offset: guess)
                continue
            }
            guard frame.sample > low.sample else { return low }
            note(frame)
            if frame.sample <= target { low = frame } else { high = frame }
        }
        return low
    }

    /// The first real frame at or after `start` and before `limit`: a header that passes its CRC-8 and
    /// whose frame passes its CRC-16.
    private func firstFrame(from start: Int64, before limit: Int64, reader: FLACFrameReader) async throws -> FLACAnchor? {
        var window: [UInt8] = []
        var at = 0
        var hasEnded = false
        while window.count < Self.searchWindow {
            if !hasEnded {
                let more = try await bytes.read(at: start + Int64(window.count), count: 64 * 1024)
                if more.isEmpty { hasEnded = true } else { window += more }
            }
            let result: (anchor: FLACAnchor?, isSettled: Bool) = window.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return (nil, false) }
                while at + 1 < buffer.count {
                    if start + Int64(at) >= limit { return (nil, true) }
                    if base[at] == 0xFF, base[at + 1] & 0xFE == 0xF8 {
                        switch reader.decode(base + at, buffer.count - at) {
                        case .frame(let header, _):
                            return (FLACAnchor(sample: header.firstSample, offset: start + Int64(at)), true)
                        case .needsMore:
                            if !hasEnded, buffer.count - at <= reader.info.frameLimit { return (nil, false) }
                        case .invalid:
                            break
                        }
                    }
                    at += 1
                }
                return (nil, false)
            }
            if result.isSettled { return result.anchor }
            if hasEnded { return nil }
        }
        return nil
    }
}

/// Reads one `FLACSong` from a place on, frame by frame, as interleaved float samples. One run's own.
final class FLACReader: SongReader {
    let song: FLACSong
    let info: FLACStreamInfo
    private let frames: FLACFrameReader
    private var window: [UInt8] = []
    private var windowBase: Int64
    private var cursor = 0
    private var wanted = 16
    private var hasEnded = false
    private var nextSample: Int64 = 0
    /// Bytes passed over since the last good frame.
    private var skipped = 0
    /// A good frame put back, to be read again after the silence that stands in for what's missing before it.
    private var gapEnd: Int64?
    /// This run began at the song's first frame, and has read a frame (`ToolboxSong.noAudio`, N124).
    private var startsAtTop = true
    private var hasSound = false

    /// The longest damaged stretch read past before the song counts as over (the give-up rule).
    static let skipLimit = 16 << 20
    /// The most frames in one piece of silence.
    static let silencePiece = 4096

    var format: SongFormat { info.format }

    init(song: FLACSong, info: FLACStreamInfo) {
        self.song = song
        self.info = info
        frames = FLACFrameReader(info: info)
        windowBase = info.audioOffset
    }

    /// The next `read` starts exactly at `frame`.
    func seek(to frame: Int64) async throws {
        let start = try await song.locate(frame)
        window = []
        windowBase = start.offset
        cursor = 0
        wanted = 16
        hasEnded = false
        nextSample = frame
        skipped = 0
        gapEnd = nil
        startsAtTop = frame == 0
        hasSound = false
    }

    /// The next piece, or nil at the song's end (or where a damaged file gives nothing more).
    func read() async throws -> PCMPiece? {
        let piece = try await nextPiece()
        if piece == nil, startsAtTop, !hasSound { throw ToolboxSong.noAudio }
        return piece
    }

    private func nextPiece() async throws -> PCMPiece? {
        let scale = 1 / Float(1 << (info.bitsPerSample - 1))
        let channels = info.channels
        while true {
            try Task.checkCancellation()
            if info.totalSamples > 0, nextSample >= info.totalSamples { return nil }
            if let gapEnd {
                // Damage skipped frames: silence for what's missing keeps the clock true.
                let count = Int(min(gapEnd - nextSample, Int64(Self.silencePiece)))
                if count > 0 {
                    defer { nextSample += Int64(count) }
                    return PCMPiece(frame: nextSample, count: count, samples: [Float](repeating: 0, count: count * channels))
                }
                self.gapEnd = nil
            }
            if window.count - cursor < wanted, !hasEnded {
                if cursor > 0 {
                    window.removeFirst(cursor)
                    windowBase += Int64(cursor)
                    cursor = 0
                }
                let more = try await song.bytes.read(at: windowBase + Int64(window.count), count: 256 * 1024)
                if more.isEmpty { hasEnded = true } else { window += more }
                if window.count < wanted, !hasEnded { continue }
            }
            let available = window.count - cursor
            if available < 2 { return nil }
            let result: FLACFrameResult = window.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return .invalid }
                // Straight to the next place that could be a frame's start.
                var at = cursor
                while at + 1 < buffer.count, !(base[at] == 0xFF && base[at + 1] & 0xFE == 0xF8) { at += 1 }
                skipped += at - cursor
                cursor = at
                return frames.decode(base + at, buffer.count - at)
            }
            guard skipped <= Self.skipLimit else { return nil }
            switch result {
            case .needsMore:
                if hasEnded {
                    // A false start near the end can't ask for more: step past it.
                    if window.count - cursor <= 2 { return nil }
                    cursor += 1
                    skipped += 1
                    wanted = 16
                } else if window.count - cursor > info.frameLimit {
                    // Longer than any frame: a false start running through damage.
                    cursor += 1
                    skipped += 1
                    wanted = 16
                } else {
                    wanted = (window.count - cursor) + 1
                }
            case .invalid:
                cursor += 1
                skipped += 1
                wanted = 16
            case .frame(let header, let length):
                let end = info.totalSamples > 0
                    ? min(header.firstSample + Int64(header.blockSize), info.totalSamples)
                    : header.firstSample + Int64(header.blockSize)
                guard info.totalSamples == 0 || header.firstSample < info.totalSamples else {
                    // A frame that says it starts past the song's end is damage too.
                    cursor += 1
                    skipped += 1
                    continue
                }
                skipped = 0
                wanted = 16
                hasSound = true
                song.note(FLACAnchor(sample: header.firstSample, offset: windowBase + Int64(cursor)))
                if header.firstSample > nextSample {
                    // Decoded again after the silence.
                    gapEnd = header.firstSample
                    continue
                }
                cursor += length
                let from = Int(nextSample - header.firstSample)
                let count = Int(end - header.firstSample) - from
                guard count > 0 else { continue }
                var out = [Float](repeating: 0, count: count * channels)
                out.withUnsafeMutableBufferPointer { samples in
                    for channel in 0..<channels {
                        let plane = frames.planes[channel] + from
                        for index in 0..<count { samples[index * channels + channel] = Float(plane[index]) * scale }
                    }
                }
                defer { nextSample = end }
                return PCMPiece(frame: nextSample, count: count, samples: out)
            }
        }
    }
}
