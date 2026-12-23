@preconcurrency import AVFoundation
import Foundation

/// N95: crossfade on Navinx's own engine. One renderer can't play two songs at once, so the feed mixes them
/// before they go in: the outgoing song's last seconds and the incoming song's first, on an
/// equal-power curve (D88: the incoming at sin, the outgoing at cos, of the share of the overlap
/// gone, ×π/2). The overlap is laid out in song time, `Crossfade.length × speed` song seconds, so at a steady
/// speed it lasts `length` wall seconds.
enum SongOverlap {
    /// The two levels `share` (0…1) of the way through an overlap.
    static func levels(_ share: Double) -> (outgoing: Float, incoming: Float) {
        let share = min(max(share, 0), 1)
        return (Float(cos(share * .pi / 2)), Float(sin(share * .pi / 2)))
    }

    /// Where the outgoing song's overlap starts, as its frame: `seconds` before its end (its frame count, or
    /// the listed length when its format doesn't say), never inside its own fade-in (`notBefore`). Nil when
    /// there's no end to count back from or no overlap.
    static func startFrame(_ format: SongFormat, seconds: TimeInterval, listedDuration: TimeInterval, notBefore: Int64) -> Int64? {
        guard let end = endFrame(format, listedDuration: listedDuration) else { return nil }
        let length = Int64((seconds * Double(format.sampleRate)).rounded())
        guard length > 0 else { return nil }
        return max(end - length, notBefore)
    }

    /// The outgoing song's last frame + 1: its own count, else its listed length.
    static func endFrame(_ format: SongFormat, listedDuration: TimeInterval) -> Int64? {
        if format.frameCount > 0 { return format.frameCount }
        let listed = Int64((listedDuration * Double(format.sampleRate)).rounded())
        return listed > 0 ? listed : nil
    }

    /// How an overlap from `from` to the outgoing song's `end` is cut: `lead` frames of the outgoing song alone
    /// first (fewer than one step), then `outgoing` frames mixed, during which the incoming song gives `incoming`
    /// of its own. Both rates fit the mix's length exactly (a 44.1 kHz song into a 48 kHz one moves in steps of
    /// 147 frames, 3.3 ms), so the incoming song carries on after the mix on its own timeline with no gap or
    /// overlap of even a sample. Nil when the overlap is shorter than one step.
    struct Cut: Equatable {
        var lead: Int64
        var outgoing: Int64
        var incoming: Int64
    }

    static func cut(from: Int64, end: Int64, outgoingRate: Int, incomingRate: Int) -> Cut? {
        guard outgoingRate > 0, incomingRate > 0, end > from else { return nil }
        let common = gcd(outgoingRate, incomingRate)
        let step = Int64(outgoingRate / common)
        let mixed = (end - from) / step * step
        guard mixed > 0 else { return nil }
        return Cut(lead: end - from - mixed, outgoing: mixed, incoming: mixed / step * Int64(incomingRate / common))
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return a
    }

    /// `incoming` (the same format and length) mixed into `outgoing`: frames `at`… of an overlap `length` frames
    /// long, each song at its own gain (ReplayGain) on the curve.
    static func mix(
        _ outgoing: inout [Float], _ incoming: [Float], channels: Int, at: Int64, of length: Int64,
        gains: (outgoing: Float, incoming: Float)
    ) {
        let frames = min(outgoing.count, incoming.count) / max(channels, 1)
        guard frames > 0, length > 0 else { return }
        for frame in 0..<frames {
            let (fall, rise) = levels(Double(at + Int64(frame)) / Double(length))
            let old = fall * gains.outgoing, new = rise * gains.incoming
            let base = frame * channels
            for channel in 0..<channels {
                outgoing[base + channel] = outgoing[base + channel] * old + incoming[base + channel] * new
            }
        }
    }

    /// ReplayGain baked into a song's samples (N95): the multiplier the player works out from the song's tags
    /// and the settings (`ReplayGainSettings.multiplier`, never above 1, and capped by the peak when clipping is
    /// prevented).
    static func bake(_ samples: inout [Float], gain: Float) {
        guard gain != 1 else { return }
        for index in samples.indices { samples[index] *= gain }
    }

    /// Whether two formats need no conversion between them to be mixed.
    static func isSame(_ left: SongFormat, _ right: SongFormat) -> Bool {
        left.sampleRate == right.sampleRate && left.channels == right.channels && left.channelLayout == right.channelLayout
    }
}

/// One run's way through a song, frame by frame (N95): pieces cut at a frame when asked, or exactly so many
/// frames at a time, silence past the end.
final class PieceCursor {
    let reader: any SongReader
    private var leftover: PCMPiece?
    private(set) var isEnded = false
    /// The frame the next read starts at.
    private(set) var position: Int64

    var format: SongFormat { reader.format }

    init(_ reader: any SongReader, at position: Int64, leftover: PCMPiece? = nil) {
        self.reader = reader
        self.position = leftover?.frame ?? position
        self.leftover = leftover
    }

    /// The next piece, ending at `limit` at the latest when the piece starts before it.
    func read(until limit: Int64? = nil) async throws -> PCMPiece? {
        var next = leftover
        leftover = nil
        if next == nil, !isEnded { next = try await reader.read() }
        guard var piece = next else {
            isEnded = true
            return nil
        }
        if let limit, piece.frame < limit, piece.frame + Int64(piece.count) > limit {
            let channels = format.channels
            let keep = Int(limit - piece.frame)
            leftover = PCMPiece(
                frame: limit, count: piece.count - keep, samples: Array(piece.samples[(keep * channels)..<(piece.count * channels)])
            )
            piece = PCMPiece(frame: piece.frame, count: keep, samples: Array(piece.samples[0..<(keep * channels)]))
        }
        position = piece.frame + Int64(piece.count)
        return piece
    }

    /// Exactly `count` frames, channels interleaved: silence for any past the song's end.
    func take(_ count: Int) async throws -> [Float] {
        let channels = format.channels
        var out: [Float] = []
        out.reserveCapacity(count * channels)
        while out.count < count * channels {
            let missing = count - out.count / channels
            guard let piece = try await read(until: position + Int64(missing)) else { break }
            out.append(contentsOf: piece.samples[0..<(piece.count * channels)])
        }
        if out.count < count * channels { out.append(contentsOf: repeatElement(0, count: count * channels - out.count)) }
        return out
    }
}

/// The incoming song's first frames during an overlap (N95), in the outgoing song's format: as they are when the
/// formats match, else through the system's converter (another rate, other channels). After the overlap the song
/// goes on in its own format from exactly the frame the overlap ended at (`remainder`).
final class OverlapHead {
    private let cursor: PieceCursor
    private let incoming: SongFormat
    private let outgoing: SongFormat
    /// The incoming song's frames the overlap takes.
    private let frames: Int64
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat?

    // Converting: the incoming song's frames read so far, from `base`, and how many the converter has had.
    private var native: [Float] = []
    private var base: Int64 = 0
    private var given: Int64 = 0
    /// Frames past the overlap the converter gets as well, so its filter ends the overlap on real sound.
    static let pad: Int64 = 1024

    /// Nil when the system can't convert between the two formats (the songs then join without an overlap).
    init?(_ cursor: PieceCursor, outgoing: SongFormat, frames: Int64) {
        self.cursor = cursor
        incoming = cursor.format
        self.outgoing = outgoing
        self.frames = frames
        if SongOverlap.isSame(incoming, outgoing) {
            converter = nil
            inputFormat = nil
            outputFormat = nil
            return
        }
        guard let input = Self.audioFormat(incoming), let output = Self.audioFormat(outgoing),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        converter.primeMethod = .normal
        // More channels into fewer are mixed down (a 5.1 song into a stereo one), not cut off.
        converter.downmix = true
        self.converter = converter
        inputFormat = input
        outputFormat = output
    }

    /// The incoming song's frames read so far, and whether that was all of it (N125).
    var framesRead: Int64 { cursor.position }
    var isEnded: Bool { cursor.isEnded }

    /// Whether the incoming song is converted during the overlap (tests).
    var converts: Bool { converter != nil }

    static func audioFormat(_ format: SongFormat) -> AVAudioFormat? {
        guard format.sampleRate > 0, format.channels > 0,
              let layout = AVAudioChannelLayout(layoutTag: format.channelLayout),
              layout.channelCount == AVAudioChannelCount(format.channels) else { return nil }
        return AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(format.sampleRate), interleaved: true, channelLayout: layout
        )
    }

    /// The next `count` frames of the overlap in the outgoing song's format; silence past the incoming song's end.
    func take(_ count: Int) async throws -> [Float] {
        guard let converter, let inputFormat, let outputFormat else { return try await cursor.take(count) }
        let outChannels = outgoing.channels, inChannels = incoming.channels
        let ratio = Double(incoming.sampleRate) / Double(outgoing.sampleRate)
        let limit = frames + Self.pad
        var out: [Float] = []
        out.reserveCapacity(count * outChannels)
        var idle = 0
        while out.count < count * outChannels, idle < 3 {
            let wanted = count - out.count / outChannels
            try await fill(through: min(limit, given + Int64((Double(wanted) * ratio).rounded(.up)) + 256))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(wanted)) else { break }
            var failure: NSError?
            let status = converter.convert(to: buffer, error: &failure) { [self] packets, status in
                let available = base + Int64(native.count / inChannels) - given
                let giving = min(available, limit - given, Int64(packets))
                guard giving > 0 else {
                    status.pointee = given >= limit || cursor.isEnded ? .endOfStream : .noDataNow
                    return nil
                }
                guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(giving)),
                      let target = input.floatChannelData?[0] else {
                    status.pointee = .endOfStream
                    return nil
                }
                let from = Int(given - base) * inChannels
                native.withUnsafeBufferPointer { source in
                    target.update(from: source.baseAddress! + from, count: Int(giving) * inChannels)
                }
                input.frameLength = AVAudioFrameCount(giving)
                given += giving
                status.pointee = .haveData
                return input
            }
            let made = Int(buffer.frameLength)
            if made > 0, let samples = buffer.floatChannelData?[0] {
                out.append(contentsOf: UnsafeBufferPointer(start: samples, count: made * outChannels))
                idle = 0
            } else {
                idle += 1
            }
            if status == .endOfStream || status == .error { break }
        }
        if out.count > count * outChannels { out.removeLast(out.count - count * outChannels) }
        if out.count < count * outChannels { out.append(contentsOf: repeatElement(0, count: count * outChannels - out.count)) }
        // What the converter has had and the overlap's end are behind: only the song's own carrying-on is kept.
        let keepFrom = min(given, frames)
        if keepFrom > base {
            native.removeFirst(min(Int(keepFrom - base) * inChannels, native.count))
            base = keepFrom
        }
        return out
    }

    /// Reads the incoming song until `frame` is in (or it ends).
    private func fill(through frame: Int64) async throws {
        let channels = incoming.channels
        while base + Int64(native.count / channels) < frame, let piece = try await cursor.read() {
            native.append(contentsOf: piece.samples[0..<(piece.count * channels)])
        }
    }

    /// The incoming song from the frame the overlap ended at, in its own format.
    func remainder() -> PieceCursor {
        guard converter != nil else { return cursor }
        let channels = incoming.channels
        let have = base + Int64(native.count / channels)
        guard have > frames, frames >= base else { return PieceCursor(cursor.reader, at: max(have, frames)) }
        let from = Int(frames - base) * channels
        let piece = PCMPiece(frame: frames, count: Int(have - frames), samples: Array(native[from...]))
        return PieceCursor(cursor.reader, at: frames, leftover: piece)
    }
}
