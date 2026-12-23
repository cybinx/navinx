@preconcurrency import AVFoundation
import CoreMedia
import Synchronization

/// The sound's way out for Navinx's own engine (N87): one `AVSampleBufferAudioRenderer` on one
/// `AVSampleBufferRenderSynchronizer`. Beside the system's own player this is Apple's only route to buffered AirPlay 2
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
    /// Why the renderer stopped rendering for good, once it has (N90). Apple: a failed renderer is "terminal status
    /// from which recovery is not always possible", so the engine never starts a song on it again: it makes a new one.
    private let failure = Mutex<String?>(nil)
    private var observers: [any NSObjectProtocol] = []
    /// The system threw away what was enqueued (an interruption, a route change, an output format change):
    /// everything from the playhead on must be enqueued again. Told how it was said, for the log (N103).
    private let onSystemFlush: @Sendable (_ why: String) -> Void

    init(usesReceiver: Bool = true, onSystemFlush: @escaping @Sendable (_ why: String) -> Void) {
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
                ) { [onSystemFlush] _ in onSystemFlush("flushed automatically (notification)") },
                center.addObserver(
                    forName: .AVSampleBufferAudioRendererOutputConfigurationDidChange, object: renderer, queue: nil
                ) { [onSystemFlush] _ in onSystemFlush("output configuration changed (notification)") },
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
    var time: CMTime { frozenTime.withLock { $0 } ?? synchronizer.currentTime() }
    var isRunning: Bool { synchronizer.rate != 0 }
    /// The renderer has all it takes for now: a sender is waiting for room.
    var isFull: Bool { isWaiting.withLock { $0 } }

    /// The renderer has failed and won't render again (N90). With iOS 27's receiver, what its answers said (an
    /// enqueue refused or throwing, a failure while idle); with iOS 26's calls, also the renderer's own status,
    /// which catches a failure while nothing is being enqueued (paused, between songs). **Never ask a renderer fed
    /// through the receiver for its status** (deprecated there): on the simulator, asked at each Play it brought a
    /// system flush into a join test that has none, and asked per buffer the gapless-join test failed in both runs. A receiver's renderer failing while paused is found
    /// at the first enqueue after Play, and replaced then.
    var isBroken: Bool {
        if failure.withLock({ $0 != nil }) { return true }
        return receiverBox == nil && renderer.status == .failed
    }

    /// Notes the renderer's failure, once, in the log. `error` nil: only a message.
    func markBroken(_ what: String, error: (any Error)? = nil) {
        let detail = error.map(PlaybackLog.describe) ?? renderer.error.map(PlaybackLog.describe) ?? "no error"
        let isFirst = failure.withLock { failure -> Bool in
            guard failure == nil else { return false }
            failure = "\(what): \(detail)"
            return true
        }
        guard isFirst else { return }
        PlaybackLog.log.error("own engine: sound output failed (\(what, privacy: .public); \(detail, privacy: .public))")
    }

    /// Tests: the renderer behaves as one that has failed.
    func breakForTests() {
        markBroken("broken for a test")
    }

    /// Tests (N103): what the system does at an interruption or a route change. Everything enqueued is thrown away
    /// by a flush the engine didn't ask for: through iOS 27's receiver a send waiting for room is cancelled (as by
    /// any flush) and nothing else is said; with iOS 26's calls the renderer posts its notification.
    func flushAsTheSystemWouldForTests() {
        if #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver {
            receiver.flush()
            return
        }
        renderer.flush()
        NotificationCenter.default.post(name: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer)
    }

    /// Tests (N103): the clock stands still while its rate says it runs (a renderer that renders nothing: the
    /// session taken away under it, say). Nil: the synchronizer's own clock.
    private let frozenTime = Mutex<CMTime?>(nil)
    func freezeClockForTests() {
        let now = synchronizer.currentTime()
        frozenTime.withLock { $0 = now }
    }

    /// The speed the clock runs at when it runs (N93): the song's time goes this many seconds a second. The
    /// timeline stays in song time, so the clock's mapping to a song's place holds at every speed.
    private let speedBox = Mutex<Float>(1)
    var speed: Float {
        get { speedBox.withLock { $0 } }
        set { speedBox.withLock { $0 = newValue } }
    }

    /// How the renderer stretches the sound off 1× (N93). Apple's header: changing it while the clock runs may
    /// drop the rate to 0 for a moment, so the engine changes it only with the clock held, before enqueuing
    /// again (a new output, or a flush).
    var pitchAlgorithm: AVAudioTimePitchAlgorithm {
        get { renderer.audioTimePitchAlgorithm }
        set { renderer.audioTimePitchAlgorithm = newValue }
    }

    func run() {
        meantToRun.withLock { $0 = true }
        synchronizer.rate = speed
    }

    func hold() {
        meantToRun.withLock { $0 = false }
        synchronizer.rate = 0
    }

    /// Stops the clock and sets it to the timeline's start.
    func rewind() {
        meantToRun.withLock { $0 = false }
        synchronizer.setRate(0, time: .zero)
    }

    /// The engine last set the clock running (N103): a rate of 0 then is the system's doing (an interruption).
    private let meantToRun = Mutex(false)
    var isMeantToRun: Bool { meantToRun.withLock { $0 } }

    /// Hands one buffer to the renderer, waiting until it has room.
    func send(_ buffer: sending CMSampleBuffer) async throws -> Sent {
        // A failed renderer takes nothing more (N90): the engine makes a new one.
        if isBroken {
            markBroken("renderer status failed")
            return .failed("The audio output failed")
        }
        if #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver {
            let ready = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer: buffer)
            isWaiting.withLock { $0 = true }
            defer { isWaiting.withLock { $0 = false } }
            let result: AVSampleBufferAudioRenderer.Receiver.EnqueueResult
            do {
                result = try await receiver.enqueue(ready)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                markBroken("enqueue threw", error: error)
                return .failed("The audio output failed")
            }
            switch result {
            case .enqueued:
                return .taken
            case .enqueuedWithSuggestedFlush(let reasons):
                report(reasons)
                return .taken
            case .cancelledDueToFlush:
                return .flushed
            case .cancelledDueToError(let error):
                markBroken("enqueue refused", error: error)
                return .failed("The audio output failed")
            @unknown default:
                return .taken
            }
        }
        while !renderer.isReadyForMoreMediaData {
            isWaiting.withLock { $0 = true }
            await waitForRoom()
            if Task.isCancelled {
                isWaiting.withLock { $0 = false }
                throw CancellationError()
            }
        }
        isWaiting.withLock { $0 = false }
        renderer.enqueue(buffer)
        if renderer.status == .failed {
            markBroken("renderer status failed")
            return .failed("The audio output failed")
        }
        return .taken
    }

    /// How often a full renderer is looked at anyway, should its call not come.
    static let roomCheck: Duration = .seconds(1)
    /// How often a send has waited so (tests).
    let roomWaits = Mutex(0)
    private let roomQueue = DispatchQueue(label: "navinx.renderer-room", qos: .userInitiated)

    /// iOS 26's calls: until the renderer asks for more (N125; looked at every 20 ms before, 47 wakeups a second for as
    /// long as the player was paused), a second has passed, or the send is cancelled.
    private func waitForRoom() async {
        roomWaits.withLock { $0 += 1 }
        let room = OneAnswer<Void>()
        let check = Task {
            try? await Task.sleep(for: Self.roomCheck)
            room.give(())
        }
        // Asked again and again while there's room: the first is enough.
        renderer.requestMediaDataWhenReady(on: roomQueue) { room.give(()) }
        await withTaskCancellationHandler {
            await room.wait()
        } onCancel: {
            room.give(())
        }
        renderer.stopRequestingMediaData()
        check.cancel()
    }

    @available(iOS 27.0, macOS 27.0, *)
    private func report(_ reasons: [AVSampleBufferAudioRenderer.Receiver.SuggestedFlushReason]) {
        let said = reasons.map { reason in
            switch reason {
            case .wasFlushedAutomatically: "flushed automatically"
            case .outputConfigurationChanged: "output configuration changed"
            @unknown default: "unknown"
            }
        }
        onSystemFlush("suggested by an enqueue: \(said.joined(separator: ", "))")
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
    /// through the receiver; iOS 26's notifications need no one waiting. Returns when cancelled, or when the
    /// renderer fails (marked broken: the engine's clock check finds it).
    func watchWhileIdle() async {
        guard #available(iOS 27.0, macOS 27.0, *), let receiver = receiverBox as? AVSampleBufferAudioRenderer.Receiver else { return }
        for await event in receiver.renderingEventsAfterFinishedEnqueuing {
            if Task.isCancelled { return }
            switch event {
            case .wasFlushedAutomatically: onSystemFlush("flushed automatically while idle")
            case .outputConfigurationChanged: onSystemFlush("output configuration changed while idle")
            case .failed(let error):
                markBroken("failed while idle", error: error)
                return
            @unknown default: break
            }
        }
    }
}

/// Makes the renderer's sample buffers: 32-bit float PCM, channels interleaved, in the song's channel layout.
struct SampleBufferMaker {
    private var formats: [String: CMAudioFormatDescription] = [:]

    private mutating func description(_ format: SongFormat) -> CMAudioFormatDescription? {
        let sampleRate = format.sampleRate, channels = format.channels
        let key = "\(sampleRate)/\(channels)/\(format.channelLayout)"
        if let known = formats[key] { return known }
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(4 * channels),
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0
        )
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = format.channelLayout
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
    mutating func make(_ piece: PCMPiece, format song: SongFormat, at time: CMTime) -> CMSampleBuffer? {
        let channels = song.channels
        guard piece.count > 0, piece.samples.count >= piece.count * channels,
              let format = description(song) else { return nil }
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
