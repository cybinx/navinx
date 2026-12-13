@preconcurrency import AVFoundation
import CoreMedia
import Synchronization

/// The sound's way out for Navinx's own engine (N87): one `AVSampleBufferAudioRenderer` on one
/// `AVSampleBufferRenderSynchronizer`. Beside `AVPlayer` this is Apple's only route to buffered AirPlay 2
/// and buffered CarPlay; the long-form audio session allows one renderer per synchronizer.
///
/// iOS 27 replaced the renderer's enqueue and flush calls with a receiver got from the synchronizer;
/// iOS 26 has only the renderer's own. Both are here, picked once at `init`.
final class RendererOutput: @unchecked Sendable {
    enum Sent {
        case taken
        /// Thrown away by a flush that came meanwhile: this run of samples is over.
        case flushed
        case failed(String)
    }

    let synchronizer = AVSampleBufferRenderSynchronizer()
    let renderer = AVSampleBufferAudioRenderer()
    /// iOS 27's `AVSampleBufferAudioRenderer.Receiver`, nil on iOS 26 (and where a test asks for the old calls).
    private let receiverBox: Any?
    private let isWaiting = Mutex(false)
    private var observers: [any NSObjectProtocol] = []
    /// The system threw away what was enqueued (a route change, an output format change), from this time
    /// on the timeline when it says: everything from the playhead on must be enqueued again.
    private let onSystemFlush: @Sendable (CMTime?) -> Void

    init(usesReceiver: Bool = true, onSystemFlush: @escaping @Sendable (CMTime?) -> Void) {
        self.onSystemFlush = onSystemFlush
        // Measured (N87): with it on, the clock never started with this engine's feed.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        if #available(iOS 27.0, macOS 27.0, *), usesReceiver {
            receiverBox = synchronizer.sampleBufferReceiver(adding: renderer)
        } else {
            // iOS 26's own: the renderer added to the synchronizer, and its notifications for the flushes.
            receiverBox = nil
            synchronizer.addRenderer(renderer)
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer, queue: nil
                ) { [onSystemFlush] notification in
                    let time = (notification.userInfo?[AVSampleBufferAudioRendererFlushTimeKey] as? NSValue)?.timeValue
                    onSystemFlush(time)
                },
                center.addObserver(
                    forName: .AVSampleBufferAudioRendererOutputConfigurationDidChange, object: renderer, queue: nil
                ) { [onSystemFlush] _ in onSystemFlush(nil) },
            ]
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Whether this output feeds the renderer through iOS 27's receiver (tests).
    var usesReceiver: Bool { receiverBox != nil }

    var volume: Float {
        get { renderer.volume }
        set { renderer.volume = newValue }
    }

    /// Where the clock is, on the engine's timeline.
    var time: CMTime { synchronizer.currentTime() }
    var isRunning: Bool { synchronizer.rate != 0 }
    /// The renderer has all it takes for now: a sender is waiting for room.
    var isFull: Bool { isWaiting.withLock { $0 } }

    func run() { synchronizer.rate = 1 }
    func hold() { synchronizer.rate = 0 }
    /// Stops the clock and sets it to the timeline's start.
    func rewind() { synchronizer.setRate(0, time: .zero) }

    /// Hands one buffer to the renderer, waiting until it has room.
    func send(_ buffer: sending CMSampleBuffer) async throws -> Sent {
        if #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver {
            let ready = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer: buffer)
            isWaiting.withLock { $0 = true }
            defer { isWaiting.withLock { $0 = false } }
            switch try await receiver.enqueue(ready) {
            case .enqueued:
                return .taken
            case .enqueuedWithSuggestedFlush(let reasons):
                report(reasons)
                return .taken
            case .cancelledDueToFlush:
                return .flushed
            case .cancelledDueToError(let error):
                return .failed(error.localizedDescription)
            @unknown default:
                return .taken
            }
        }
        while !renderer.isReadyForMoreMediaData {
            isWaiting.withLock { $0 = true }
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                isWaiting.withLock { $0 = false }
                throw error
            }
        }
        isWaiting.withLock { $0 = false }
        renderer.enqueue(buffer)
        if renderer.status == .failed { return .failed(renderer.error?.localizedDescription ?? "The audio output failed") }
        return .taken
    }

    @available(iOS 27.0, macOS 27.0, *)
    private func report(_ reasons: [AVSampleBufferAudioRenderer.Receiver.SuggestedFlushReason]) {
        var time: CMTime?
        for reason in reasons {
            if case .wasFlushedAutomatically(let at) = reason { time = at }
        }
        onSystemFlush(time)
    }

    /// Everything enqueued is thrown away.
    func flush() {
        if #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver {
            receiver.flush()
        } else {
            renderer.flush()
        }
    }

    /// What's enqueued from `time` on is thrown away, the clock running on. False when the system couldn't
    /// (too near the playhead): everything must be enqueued again then.
    func flush(from time: CMTime) async -> Bool {
        if #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver {
            return await receiver.flush(fromSourceTime: time)
        }
        return await withCheckedContinuation { continuation in
            renderer.flush(fromSourceTime: time) { continuation.resume(returning: $0) }
        }
    }

    /// With nothing more to enqueue (the last song's end is in), iOS 27 tells of the system's flushes
    /// through the receiver; iOS 26's notifications need no one waiting. Returns when cancelled.
    func watchWhileIdle() async {
        guard #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver else { return }
        for await event in receiver.renderingEventsAfterFinishedEnqueuing {
            if Task.isCancelled { return }
            switch event {
            case .wasFlushedAutomatically(let time): onSystemFlush(time)
            case .outputConfigurationChanged: onSystemFlush(nil)
            case .failed: return
            @unknown default: break
            }
        }
    }
}

/// Makes the renderer's sample buffers: 32-bit float PCM, channels interleaved.
struct SampleBufferMaker {
    private var formats: [String: CMAudioFormatDescription] = [:]

    private mutating func format(sampleRate: Int, channels: Int) -> CMAudioFormatDescription? {
        let key = "\(sampleRate)/\(channels)"
        if let known = formats[key] { return known }
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0
        )
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        var made: CMAudioFormatDescription?
        let status = withUnsafePointer(to: &layout) { layout in
            CMAudioFormatDescriptionCreate(
                allocator: nil, asbd: &description, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: layout,
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &made
            )
        }
        guard status == noErr, let made else { return nil }
        formats[key] = made
        return made
    }

    /// `piece` as a sample buffer stamped `time`. Nil when the system won't make one.
    mutating func make(_ piece: PCMPiece, sampleRate: Int, channels: Int, at time: CMTime) -> CMSampleBuffer? {
        guard piece.count > 0, piece.samples.count >= piece.count * channels,
              let format = format(sampleRate: sampleRate, channels: channels) else { return nil }
        let length = piece.count * channels * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == noErr, let block else { return nil }
        let copied = piece.samples.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: piece.count,
            presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer
        ) == noErr else { return nil }
        return buffer
    }
}
