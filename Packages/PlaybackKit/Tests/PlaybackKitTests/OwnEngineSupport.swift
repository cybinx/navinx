import AVFoundation
import Foundation
@testable import PlaybackKit

/// Test audio for the own engine (N87): tones with a little noise, written as FLAC by the system's encoder.
enum TestAudio {
    static func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OwnEngineTests", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// `seconds` of a tone as a FLAC file (or, `flac` false, a CAF file of plain PCM).
    static func tone(
        seconds: Double, sampleRate: Double = 44100, channels: Int = 1, bits: Int = 16, pitch: Float = 440, flac: Bool = true
    ) throws -> URL {
        let url = try directory().appending(path: "\(UUID().uuidString).\(flac ? "flac" : "caf")")
        let settings: [String: Any]
        if flac {
            var flacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: bits,
            ]
            // More than two channels need their layout (N91): FLAC's order, as the decoder names it.
            if channels > 2, let layout = AVAudioChannelLayout(layoutTag: FLACFormat.channelLayout(channels)) {
                flacSettings[AVChannelLayoutKey] = Data(bytes: layout.layout, count: MemoryLayout<AudioChannelLayout>.size)
            }
            settings = flacSettings
        } else {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)) else {
                throw CocoaError(.featureUnsupported)
            }
            settings = format.settings
        }
        // The system's FLAC encoder takes its width from the samples it's handed: 16-bit integers for a
        // 16-bit file, floats for a 24-bit one.
        let isNarrow = flac && bits == 16
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: isNarrow ? .pcmFormatInt16 : .pcmFormatFloat32, interleaved: false
        )
        let frames = AVAudioFrameCount(seconds * sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw CocoaError(.featureUnsupported)
        }
        buffer.frameLength = frames
        var seed: UInt32 = 12345
        for channel in 0..<channels {
            for frame in 0..<Int(frames) {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Float(Int32(bitPattern: seed) >> 16) / 32768 * 0.01
                let wave = 0.2 * sin(2 * .pi * pitch * Float(channel + 1) * Float(frame) / Float(sampleRate))
                if isNarrow {
                    buffer.int16ChannelData?[channel][frame] = Int16((wave + noise) * 32767)
                } else {
                    buffer.floatChannelData?[channel][frame] = wave + noise
                }
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// The file as the system reads it: every sample, channels interleaved.
    static func reference(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let data = buffer.floatChannelData else { return [] }
        try file.read(into: buffer)
        let channels = Int(file.processingFormat.channelCount)
        var out = [Float](repeating: 0, count: Int(buffer.frameLength) * channels)
        for channel in 0..<channels {
            for frame in 0..<Int(buffer.frameLength) { out[frame * channels + channel] = data[channel][frame] }
        }
        return out
    }
}

/// A server for `SongBytes`: answers ranged requests from `blob`, chunk by chunk on `queue`.
final class BlobConnections: FeedConnections, @unchecked Sendable {
    private final class Sending: FeedTask {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    let queue: DispatchQueue
    let blob: Data
    private(set) var generation = 0
    private(set) var renewals = 0
    /// Each request's first byte.
    private(set) var starts: [Int64] = []
    /// The next requests each break off, as a lost connection, after this many bytes.
    var cuts: [Int] = []
    /// No network: every request fails at once.
    var isDown = false
    /// The network goes with the first cut.
    var goesDownAfterCut = false
    /// Every request gets this status instead of the bytes.
    var status: Int?
    /// The whole song with no length and no ranges, as a transcoding server sends.
    var sendsWholeOnly = false
    var chunk = 64 * 1024
    var chunkDelay: TimeInterval = 0
    private var waiters: [@Sendable () -> Void] = []

    init(queue: DispatchQueue, blob: Data) {
        self.queue = queue
        self.blob = blob
    }

    func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
        let sending = Sending()
        let range = (request.value(forHTTPHeaderField: "Range") ?? "").dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
        let offset = range.first.flatMap { Int($0) } ?? 0
        // A closed range (a head's, N96) ends where it says.
        let last = range.count > 1 ? Int(range[1]).map { min($0, blob.count - 1) } : nil
        starts.append(Int64(offset))
        guard let url = request.url else { return sending }
        queue.async { [self] in
            if isDown {
                handler.finished(URLError(.notConnectedToInternet))
                return
            }
            var headers = ["Content-Type": "audio/flac"]
            var code = 206
            if let status {
                code = status
            } else if sendsWholeOnly {
                code = 200
            } else {
                headers["Content-Range"] = "bytes \(offset)-\(last ?? blob.count - 1)/\(blob.count)"
                headers["Content-Length"] = "\((last ?? blob.count - 1) + 1 - offset)"
            }
            guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers),
                  handler.received(response) == .allow else {
                handler.finished(URLError(.cancelled))
                return
            }
            var end = status == nil && !sendsWholeOnly ? (last ?? blob.count - 1) + 1 : blob.count
            var isCut = false
            if !cuts.isEmpty {
                end = min(end, offset + cuts.removeFirst())
                isCut = true
            }
            deliver(from: offset, to: end, isCut: isCut, sending: sending, handler: handler)
        }
        return sending
    }

    private func deliver(from offset: Int, to end: Int, isCut: Bool, sending: Sending, handler: any FeedTaskHandler) {
        guard !sending.isCancelled else {
            handler.finished(URLError(.cancelled))
            return
        }
        guard offset < end else {
            if isCut, goesDownAfterCut { isDown = true }
            handler.finished(isCut ? URLError(.networkConnectionLost) : nil)
            return
        }
        let upper = min(end, offset + chunk)
        handler.received(blob.subdata(in: offset..<upper))
        queue.asyncAfter(deadline: .now() + chunkDelay) { [self] in
            deliver(from: upper, to: end, isCut: isCut, sending: sending, handler: handler)
        }
    }

    func renew(ifStill generation: Int) {
        if generation == self.generation { networkChanged() }
    }

    func whenRenewed(_ action: @escaping @Sendable () -> Void) {
        waiters.append(action)
    }

    func networkChanged() {
        generation += 1
        renewals += 1
        let all = waiters
        waiters.removeAll()
        for waiter in all { waiter() }
    }
}
