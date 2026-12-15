import Foundation
import SubsonicKit

/// A song's bytes for Navinx's own engine (N87): a downloaded file, or a stream fetched by range over the
/// app's own session (`FeedSession`: the device's certificate, HTTP/3 and the knock where a server takes
/// them), for every server.
///
/// Every byte that arrives is written at its own offset into a temporary file (unlinked at once, so it
/// goes with the last close, a crash included), so a place fetched before costs no request and memory
/// stays small. One request runs at a time, open-ended from where the reader is; a read far from it
/// replaces it. A dropped connection is asked again at the missing byte by C68's rules (`FeedRetry`: a
/// growing wait, at once on a network change, on a fresh session, for the window); only then does the song
/// fail, for the network's sake.
final class SongBytes: @unchecked Sendable {
    enum Trouble: Error, Equatable {
        /// The network's (C68): the model loads the song again once the network is back.
        case network(String)
        /// The server's answer isn't the song's bytes: an HTTP status, a part that doesn't say where it
        /// starts, another length than before.
        case refused(String)
        /// The stream comes whole only, with no length (the server is transcoding it): not for this engine.
        case wholeOnly
        /// The head this store started from (N89) isn't the server's song any more (another length): it's
        /// thrown away, and the song starts again from the server's bytes.
        case staleHead
        /// The file can't be opened or read.
        case file
        case closed
    }

    let url: URL
    let isFile: Bool
    private let connections: any FeedConnections
    private let retry: FeedRetry
    private let queue: DispatchQueue
    private let now: @Sendable () -> Date
    private let heads: SongHeads?

    // Under `lock`.
    private let lock = NSLock()
    private var descriptor: Int32 = -1
    private var ranges: [Range<Int64>] = []
    private var total: Int64?
    private var failure: Trouble?
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var waiterCount = 0
    /// Where a reader waits for bytes that aren't here.
    private var wanted: Int64?
    private var bytesPerSecond = 0.0
    private var requestStarts: [Int64] = []
    /// It started from a head fetched ahead (N89), not yet checked against the server's answer.
    private var headUnchecked = false
    private var seededLength: Int64 = 0

    // On `queue` only.
    private var fetch: ByteFetch?
    private var pendingTry: DispatchWorkItem?
    private var resumeAt: Int64 = 0
    /// When the connection first dropped, in this run of tries; nil while bytes are coming.
    private var droppedAt: Date?
    private var attempts = 0

    init(
        url: URL, connections: any FeedConnections = FeedSession.shared, retry: FeedRetry = .standard,
        queue: DispatchQueue = StreamFeeder.queue, now: @escaping @Sendable () -> Date = { Date() },
        heads: SongHeads? = .shared
    ) {
        self.url = url
        self.connections = connections
        self.retry = retry
        self.queue = queue
        self.now = now
        self.heads = heads
        isFile = url.isFileURL
        if isFile {
            descriptor = open(url.path, O_RDONLY)
            var status = stat()
            if descriptor >= 0, fstat(descriptor, &status) == 0 {
                total = Int64(status.st_size)
                ranges = status.st_size > 0 ? [0..<Int64(status.st_size)] : []
            } else {
                failure = .file
            }
        } else {
            let path = FileManager.default.temporaryDirectory.appending(path: "navinx-song-\(UUID().uuidString)").path
            descriptor = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
            if descriptor >= 0 { unlink(path) } else { failure = .file }
            if descriptor >= 0, let head = heads?.head(for: url) { seed(with: head) }
        }
    }

    /// N89: the song's head, fetched ahead, is here before anyone reads; the rest is asked for at once, from
    /// where it ends. The server's first answer checks it (`received`).
    private func seed(with head: SongHeads.Head) {
        let wrote = head.bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, head.bytes.count, 0) }
        guard wrote == head.bytes.count, wrote > 0 else { return }
        ranges = [0..<Int64(wrote)]
        total = head.total
        headUnchecked = true
        seededLength = Int64(wrote)
        wanted = Int64(wrote)
        queue.async { self.steer() }
    }

    /// How many bytes it started with from a head fetched ahead (N89); 0 for none.
    var headLength: Int64 { lock.withLock { seededLength } }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    // MARK: What's here

    var totalLength: Int64? { lock.withLock { total } }
    var trouble: Trouble? { lock.withLock { failure } }
    /// Each request's first byte, in order (tests, and the live check).
    var requests: [Int64] { lock.withLock { requestStarts } }

    /// Every byte from `offset` to the song's end is here.
    func isHere(from offset: Int64) -> Bool {
        lock.withLock {
            guard let total else { return false }
            if offset >= total { return true }
            return covering(offset).map { $0.upperBound >= total } ?? false
        }
    }

    func has(_ offset: Int64, count: Int) -> Bool {
        lock.withLock { covering(offset).map { $0.upperBound >= offset + Int64(count) } ?? false }
    }

    /// What the connection brings in a tenth of a second (48...256 KiB): near enough to a seek's target to
    /// decode forward from rather than look closer.
    var nearBytes: Int64 {
        lock.withLock { bytesPerSecond > 0 ? min(256 * 1024, max(48 * 1024, Int64(bytesPerSecond * 0.1))) : 160 * 1024 }
    }

    /// A read this far past the running request's head waits for it; farther, a new request starts there:
    /// what the connection brings in a quarter of a second, about what a new request takes to answer.
    private var hop: Int64 {
        bytesPerSecond > 0 ? min(8 << 20, max(96 * 1024, Int64(bytesPerSecond * 0.25))) : 192 * 1024
    }

    // MARK: Reading

    /// Starts fetching from the beginning with nobody reading yet (the song lined up next).
    func warmUp() {
        let needed = lock.withLock { () -> Bool in
            // From the first missing byte: after a head fetched ahead (N89), from where it ends.
            let from = covering(0)?.upperBound ?? 0
            guard !isFile, failure == nil, wanted == nil, total.map({ from < $0 }) ?? true else { return false }
            wanted = from
            return true
        }
        if needed { queue.async { self.steer() } }
    }

    /// 1...`count` bytes at `offset`, waiting for them to arrive; empty at the song's end.
    func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        guard offset >= 0, count > 0 else { return [] }
        while true {
            try Task.checkCancellation()
            let found: [UInt8]? = try lock.withLock {
                guard descriptor >= 0 else { throw failure ?? Trouble.closed }
                if let total, offset >= total { return [] }
                // What's here is read whatever happened since: a song plays on to its first missing byte.
                if let range = covering(offset) {
                    let length = Int(min(Int64(count), range.upperBound - offset))
                    var out = [UInt8](repeating: 0, count: length)
                    let got = out.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, length, offset) }
                    guard got > 0 else { throw Trouble.file }
                    if got < length { out.removeLast(length - got) }
                    return out
                }
                if let failure { throw failure }
                if isFile { return [] }
                wanted = offset
                return nil
            }
            if let found { return found }
            queue.async { self.steer() }
            await waitForChange(at: offset)
        }
    }

    /// Exactly `count` bytes, or fewer only at the song's end.
    func readFully(at offset: Int64, count: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        while out.count < count {
            let part = try await read(at: offset + Int64(out.count), count: count - out.count)
            if part.isEmpty { break }
            out += part
        }
        return out
    }

    /// A store that failed for the network's sake is asked again (the model loads the same song again once
    /// the network is back, C68): what it holds is kept.
    func revive() {
        lock.withLock {
            if case .network = failure { failure = nil }
        }
        queue.async {
            self.droppedAt = nil
            self.attempts = 0
        }
    }

    /// Nothing more is fetched and every reader fails; the temporary file goes.
    func close() {
        let parked: [CheckedContinuation<Void, Never>] = lock.withLock {
            if failure == nil { failure = .closed }
            if descriptor >= 0 { Darwin.close(descriptor) }
            descriptor = -1
            let all = Array(waiters.values)
            waiters = [:]
            return all
        }
        for waiter in parked { waiter.resume() }
        queue.async {
            self.pendingTry?.cancel()
            self.pendingTry = nil
            self.fetch?.task?.cancel()
            self.fetch = nil
        }
    }

    // MARK: Inside (the lock held)

    private func covering(_ offset: Int64) -> Range<Int64>? {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].contains(offset) ? ranges[low] : nil
    }

    private func add(_ range: Range<Int64>) {
        var merged = range
        var out: [Range<Int64>] = []
        var isPlaced = false
        for existing in ranges {
            if existing.upperBound < merged.lowerBound {
                out.append(existing)
            } else if existing.lowerBound > merged.upperBound {
                if !isPlaced {
                    out.append(merged)
                    isPlaced = true
                }
                out.append(existing)
            } else {
                merged = min(existing.lowerBound, merged.lowerBound)..<max(existing.upperBound, merged.upperBound)
            }
        }
        if !isPlaced { out.append(merged) }
        ranges = out
    }

    /// Call with the lock held; resume what it returns after the lock is let go.
    private func takeWaiters() -> [CheckedContinuation<Void, Never>] {
        let all = Array(waiters.values)
        waiters = [:]
        return all
    }

    private func wake() {
        let parked = lock.withLock { takeWaiters() }
        for waiter in parked { waiter.resume() }
    }

    private func fail(_ trouble: Trouble) {
        let parked: [CheckedContinuation<Void, Never>] = lock.withLock {
            if failure == nil { failure = trouble }
            return takeWaiters()
        }
        for waiter in parked { waiter.resume() }
    }

    /// Parks until something changes, unless `offset` can already be answered (checked under the same lock
    /// that parks, so no change slips between).
    private func waitForChange(at offset: Int64) async {
        let id = lock.withLock { () -> Int in
            waiterCount += 1
            return waiterCount
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let isReady = lock.withLock { () -> Bool in
                    let atEnd = total.map { offset >= $0 } ?? false
                    if Task.isCancelled || failure != nil || covering(offset) != nil || atEnd { return true }
                    waiters[id] = continuation
                    return false
                }
                if isReady { continuation.resume() }
            }
        } onCancel: {
            let parked = lock.withLock { waiters.removeValue(forKey: id) }
            parked?.resume()
        }
    }

    // MARK: Fetching (on `queue`)

    /// Points the fetching at where the reader waits: nothing when those bytes are on their way.
    private func steer() {
        let target: Int64? = lock.withLock {
            guard failure == nil, !isFile, let place = wanted else { return nil }
            if covering(place) != nil || (total.map { place >= $0 } ?? false) {
                wanted = nil
                return nil
            }
            return place
        }
        guard let target else { return }
        if pendingTry != nil {
            // Waiting to try again: the new try asks where the reader is.
            resumeAt = target
            return
        }
        if let fetch {
            let speed = lock.withLock { (hop, bytesPerSecond) }
            if target >= fetch.start, target <= fetch.head + speed.0 { return }
            // Not far ahead of a request whose speed isn't known yet: wait until it is, then choose.
            if speed.1 == 0, target >= fetch.start, target <= fetch.head + (1 << 20) { return }
        }
        start(at: target)
    }

    private func start(at offset: Int64) {
        pendingTry?.cancel()
        pendingTry = nil
        // The old request's callbacks are ignored from here: it's no longer `fetch`.
        fetch?.task?.cancel()
        guard lock.withLock({ failure == nil && descriptor >= 0 }) else {
            fetch = nil
            return
        }
        var timeout = retry.timeout
        if let droppedAt {
            // A new try lasts no longer than what's left of the window (but long enough for a handshake).
            timeout = min(retry.timeout, max(5, retry.window - now().timeIntervalSince(droppedAt)))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        let next = ByteFetch(store: self, start: offset, generation: connections.generation)
        fetch = next
        resumeAt = offset
        lock.withLock { requestStarts.append(offset) }
        next.task = connections.start(request, handler: next)
    }

    fileprivate func received(_ response: URLResponse, for source: ByteFetch) -> URLSession.ResponseDisposition {
        guard source === fetch else { return .cancel }
        guard let http = response as? HTTPURLResponse else {
            fail(.refused("no HTTP answer"))
            return .cancel
        }
        if FeedLoad.gatewayTrouble.contains(http.statusCode) {
            // The gateway couldn't reach the server (C105): tried again as a dropped connection is, once
            // this answer's end comes.
            source.answeredByGateway = true
            return .cancel
        }
        if (200..<300).contains(http.statusCode), SongReply.isNotAudio(mimeType: http.mimeType) {
            // N88: the server's answer in place of the song (Navidrome's 200 with its JSON error for a file it
            // can't read). A failure of the song's own, not the network's, and not a song for the other engine.
            fail(.refused("The server sent no audio (\(http.mimeType ?? "unknown"))"))
            return .cancel
        }
        var length: Int64?
        if http.statusCode == 206 {
            // A part must say where it starts (the byte asked for) and the whole length (C49).
            length = StreamFeeder.total(contentRange: http.value(forHTTPHeaderField: "Content-Range"), offset: source.start)
            guard length != nil else {
                fail(.refused("a part without its place"))
                return .cancel
            }
        } else if http.statusCode == 200 {
            guard http.expectedContentLength > 0 else {
                fail(.wholeOnly)
                return .cancel
            }
            // The whole song from its first byte, whatever was asked for.
            length = http.expectedContentLength
            source.start = 0
            source.head = 0
        } else {
            fail(.refused("HTTP \(http.statusCode)"))
            return .cancel
        }
        enum Check { case same, other, staleHead }
        let check = lock.withLock { () -> Check in
            if let total, total != length {
                guard headUnchecked else { return .other }
                // N89: the head fetched ahead is of another file than the server's now. Nothing of it may be
                // read any more.
                ranges = []
                self.total = length
                headUnchecked = false
                return .staleHead
            }
            total = length
            headUnchecked = false
            return .same
        }
        switch check {
        case .same:
            break
        case .other:
            // A new try must be for the same song: another length would play as another song.
            fail(.refused("another length"))
            return .cancel
        case .staleHead:
            heads?.discard(for: url)
            fail(.staleHead)
            return .cancel
        }
        source.answeredAt = now()
        wake()
        return .allow
    }

    fileprivate func received(_ data: Data, for source: ByteFetch) {
        guard source === fetch, !data.isEmpty else { return }
        var ranIntoKnownBytes = false
        let parked: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard descriptor >= 0 else { return [] }
            var at = source.head
            for region in data.regions {
                region.withUnsafeBytes { _ = pwrite(descriptor, $0.baseAddress, $0.count, at) }
                at += Int64(region.count)
            }
            add(source.head..<at)
            source.received += at - source.head
            source.head = at
            if let answeredAt = source.answeredAt {
                let flowing = now().timeIntervalSince(answeredAt)
                if flowing > 0.05, source.received >= 16384 { bytesPerSecond = Double(source.received) / flowing }
            }
            if let range = covering(at), range.upperBound > at { ranIntoKnownBytes = true }
            return takeWaiters()
        }
        for waiter in parked { waiter.resume() }
        // Coming again: a later drop gets a window of its own.
        droppedAt = nil
        attempts = 0
        // Running into bytes already here: stop, and go on after them if the song goes on.
        if ranIntoKnownBytes { carryOn(after: source.head) }
    }

    /// The fetch has reached bytes already here at `offset`: a new one from the next missing byte, if any.
    private func carryOn(after offset: Int64) {
        fetch?.task?.cancel()
        fetch = nil
        let missing: Int64? = lock.withLock {
            guard let total, let range = covering(offset) else { return nil }
            return range.upperBound < total ? range.upperBound : nil
        }
        if let missing { start(at: missing) }
    }

    fileprivate func finished(_ error: (any Error)?, for source: ByteFetch) {
        guard source === fetch else { return }
        fetch = nil
        resumeAt = source.head
        if source.answeredByGateway {
            tryAgain(after: "the gateway couldn't reach the server")
            return
        }
        let isShort = lock.withLock { total.map { source.head < $0 } ?? true }
        guard let error else {
            // An answer that ends before the song does is a dropped connection.
            if isShort { tryAgain(after: "the answer stopped short") } else { wake() }
            return
        }
        guard isShort else {
            wake()
            return
        }
        if NetworkTrouble.isNetwork(error) {
            tryAgain(after: error.localizedDescription)
        } else {
            fail(.refused(error.localizedDescription))
        }
    }

    /// The connection dropped: a new request after a short wait, or at once when a new session comes (the
    /// network changed), until the window is over (C68).
    private func tryAgain(after message: String) {
        let moment = now()
        let since = droppedAt ?? moment
        droppedAt = since
        let elapsed = moment.timeIntervalSince(since)
        guard elapsed < retry.window else {
            // With nobody waiting for the missing bytes the fetching only stops: the read that needs them
            // asks again then, with a window of its own.
            if lock.withLock({ waiters.isEmpty }) {
                droppedAt = nil
                attempts = 0
            } else {
                fail(.network(message))
            }
            return
        }
        let generation = connections.generation
        let wait = min(retry.wait(before: attempts), retry.window - elapsed)
        attempts += 1
        let item = DispatchWorkItem { [weak self] in self?.tryNow(ifStill: generation) }
        pendingTry = item
        queue.asyncAfter(deadline: .now() + wait, execute: item)
        connections.whenRenewed { [weak self] in
            guard let self else { return }
            self.queue.async { self.tryNow(ifStill: generation) }
        }
        // Readers look again: one that asks elsewhere moves the try there.
        wake()
    }

    private func tryNow(ifStill generation: Int) {
        guard let item = pendingTry else { return }
        item.cancel()
        pendingTry = nil
        // Not on the session the connection dropped on: its other connections may be as dead.
        connections.renew(ifStill: generation)
        start(at: resumeAt)
    }
}

/// One ranged request of a `SongBytes`, open-ended from `start`. Its state is touched on the feed's queue only.
private final class ByteFetch: FeedTaskHandler, @unchecked Sendable {
    weak var store: SongBytes?
    var task: (any FeedTask)?
    var start: Int64
    /// The next byte it brings.
    var head: Int64
    var received: Int64 = 0
    var answeredAt: Date?
    var answeredByGateway = false
    let generation: Int

    init(store: SongBytes, start: Int64, generation: Int) {
        self.store = store
        self.start = start
        head = start
        self.generation = generation
    }

    func received(_ response: URLResponse) -> URLSession.ResponseDisposition {
        store?.received(response, for: self) ?? .cancel
    }

    func received(_ data: Data) {
        store?.received(data, for: self)
    }

    func finished(_ error: (any Error)?) {
        store?.finished(error, for: self)
    }
}
