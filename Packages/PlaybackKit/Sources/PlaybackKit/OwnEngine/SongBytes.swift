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
///
/// N94: a transcoded stream comes in order with no length and no ranges (`allowsSequential`): its length grows as
/// its bytes arrive and is known when the answer ends (at most `sequentialLimit`), a new try gets it again from its
/// first byte, and the decoder reads as it arrives. `restart(at:)` starts the store over on another stream of the
/// song (a transcode from a time offset).
final class SongBytes: @unchecked Sendable {
    enum Trouble: Error, Equatable {
        /// The network's (C68): the model loads the song again once the network is back.
        case network(String)
        /// The server's answer isn't the song's bytes: an HTTP status, a part that doesn't say where it
        /// starts, another length than before.
        case refused(String)
        /// The stream comes whole only, with no length (the server is transcoding it), for a song that isn't
        /// asked for as a transcode: not for this engine as it is.
        case wholeOnly
        /// The head this store started from (N89) isn't the server's song any more (another length): it's
        /// thrown away, and the song starts again from the server's bytes.
        case staleHead
        /// The file can't be opened or read.
        case file
        case closed
    }

    /// N94: a sequential stream broke off (`restartsOnDrop`): its reader asks for the rest from a time. Thrown by a
    /// read of a byte that isn't here; what's here is still read.
    struct BrokenOff: Error, Equatable {}

    /// The song's address (the store's identity); requests go to `address`, which a restart changes (N94).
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
    /// Reads asked for so far (N125, `readerProgress`).
    private var readCount = 0
    /// Where a reader waits for bytes that aren't here.
    private var wanted: Int64?
    /// N128: the reads under way that found their bytes missing, between two looks as well as parked (`tryAgain`).
    private var reading = 0
    private var bytesPerSecond = 0.0
    private var requestStarts: [Int64] = []
    /// It started from a head fetched ahead (N89), not yet checked against the server's answer.
    private var headUnchecked = false
    private var seededLength: Int64 = 0
    /// Where the stream goes on from after the head (N96: past an M4A's tail, or an MP3's skipped cover); 0 for none.
    private var seededResume: Int64 = 0
    /// N94: a stream with no length and no ranges may be taken, in order (a transcode).
    private var mayBeSequential = false
    /// N94: the stream comes in order with no length: the length is known when it ends.
    private var isSequential = false
    /// N94: a sequential stream that breaks off throws `BrokenOff` at once, for its reader to ask from a time.
    private var dropsToReader = false
    /// The sequential stream broke off, for its reader to ask again from a time (`BrokenOff`).
    private var isBrokenOff = false
    /// Where requests go: `url`, or the stream a restart asked for.
    private var address: URL
    /// N123: the server (or a proxy) sent the whole song for a part of it, or says it takes no ranges: asking elsewhere
    /// gains nothing. Not told by a 200 for `bytes=0-` alone, which some servers send and still take ranges.
    private var ignoresRanges = false
    /// N123: bytes of the song have come from the server: an error of the server's after that is a passing one.
    private var hasServed = false
    /// Counts restarts: what a request of an earlier one brings is thrown away.
    private var epoch = 0
    /// The song's length as the server says it (`X-Content-Duration`, Navidrome's), seconds.
    private var serverSeconds: TimeInterval?
    private var parkingHook: (@Sendable () -> Void)?

    // On `queue` only.
    private var fetch: ByteFetch?
    private var pendingTry: DispatchWorkItem?
    private var resumeAt: Int64 = 0
    /// When the connection first dropped, in this run of tries; nil while bytes are coming.
    private var droppedAt: Date?
    private var attempts = 0
    /// N123: the most requests this song gets, whatever the server does.
    private let budget: RequestBudget
    private let budgetKey: String

    init(
        url: URL, connections: any FeedConnections = FeedSession.shared, retry: FeedRetry = .standard,
        queue: DispatchQueue = FeedSession.queue, now: @escaping @Sendable () -> Date = { Date() },
        heads: SongHeads? = .shared, budget: RequestBudget = .shared
    ) {
        self.url = url
        self.connections = connections
        self.retry = retry
        self.queue = queue
        self.now = now
        self.heads = heads
        self.budget = budget
        budgetKey = "\(ObjectIdentifier(connections).hashValue) " + (TranscodeOnlySongs.key(url) ?? url.absoluteString)
        address = url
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
    /// where it ends. The server's first answer checks it (`received`). N96: every part of it (an M4A's tail
    /// too), the rest asked for from the head's `resume`.
    private func seed(with head: SongHeads.Head) {
        for part in head.parts {
            let wrote = part.bytes.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, part.bytes.count, off_t(part.offset)) }
            guard wrote == part.bytes.count else {
                // Nothing of a head written only in part is used.
                ranges = []
                return
            }
            add(part.offset..<part.end)
        }
        guard !ranges.isEmpty else { return }
        total = head.total
        headUnchecked = true
        seededLength = head.length
        seededResume = head.resume
        wanted = head.resume
        queue.async { self.steer() }
    }

    /// How many bytes it started with from a head fetched ahead (N89); 0 for none.
    var headLength: Int64 { lock.withLock { seededLength } }

    deinit {
        if descriptor >= 0 { Darwin.close(descriptor) }
    }

    // MARK: What's here

    /// 512 MiB: about 3 h 45 min at 320 kbps; past it a sequential stream fails.
    static let sequentialLimit: Int64 = 512 << 20

    /// N94: a stream with no length and no ranges is taken, in order (set before anything is fetched).
    var allowsSequential: Bool {
        get { lock.withLock { mayBeSequential } }
        set { lock.withLock { mayBeSequential = newValue } }
    }

    /// N94: a sequential stream that breaks off throws `BrokenOff` at once instead of being asked again from its
    /// start (the server takes `timeOffset`, so the reader asks for the rest from a time).
    var restartsOnDrop: Bool {
        get { lock.withLock { dropsToReader } }
        set { lock.withLock { dropsToReader = newValue } }
    }

    /// The stream came with no length: its length is known only once it has ended.
    var isSequentialStream: Bool { lock.withLock { isSequential } }
    /// The song's length the server gave with its answer (`X-Content-Duration`), if it did.
    var serverDuration: TimeInterval? { lock.withLock { serverSeconds } }
    /// How many restarts the store has had (N94).
    var restarts: Int { lock.withLock { epoch } }

    var totalLength: Int64? { lock.withLock { total } }
    var trouble: Trouble? { lock.withLock { failure } }
    /// N125: the reads asked for so far, and whether one waits for bytes that aren't here (a slow server): neither
    /// moving on nor waiting, a decoder is busy with what it has (`SongOpening`).
    var readerProgress: (reads: Int, isWaiting: Bool) { lock.withLock { (readCount, !waiters.isEmpty) } }
    /// Each request's first byte, in order (tests, and the live check).
    var requests: [Int64] { lock.withLock { requestStarts } }
    /// Tests (N128): called by a read that found nothing, once it has asked for its bytes and before it parks.
    var beforeParkingForTests: (@Sendable () -> Void)? {
        get { lock.withLock { parkingHook } }
        set { lock.withLock { parkingHook = newValue } }
    }

    /// Every byte from `offset` to the song's end is here.
    func isHere(from offset: Int64) -> Bool {
        lock.withLock {
            guard let total else { return false }
            if offset >= total { return true }
            return covering(offset).map { $0.upperBound >= total } ?? false
        }
    }

    /// Where the bytes here from `offset` on stop (the first missing byte, or the end); nil when `offset` isn't here.
    func hereThrough(_ offset: Int64) -> Int64? {
        lock.withLock { covering(offset)?.upperBound }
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
            // From the first missing byte: after a head fetched ahead (N89), from where it goes on (N96).
            let from = covering(seededResume)?.upperBound ?? seededResume
            guard !isFile, failure == nil, wanted == nil, total.map({ from < $0 }) ?? true else { return false }
            wanted = from
            return true
        }
        if needed { queue.async { self.steer() } }
    }

    /// 1...`count` bytes at `offset`, waiting for them to arrive; empty at the song's end.
    func read(at offset: Int64, count: Int) async throws -> [UInt8] {
        guard offset >= 0, count > 0 else { return [] }
        var isCounted = false
        defer {
            if isCounted { lock.withLock { reading -= 1 } }
        }
        while true {
            try Task.checkCancellation()
            let found: [UInt8]? = try lock.withLock {
                readCount += 1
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
                if isBrokenOff { throw BrokenOff() }
                if isFile { return [] }
                wanted = offset
                if !isCounted {
                    isCounted = true
                    reading += 1
                }
                return nil
            }
            if let found { return found }
            queue.async { self.steer() }
            beforeParkingForTests?()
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
    /// the network is back, C68; a song lined up in a dead spot that is due now, N123): what it holds is kept, and
    /// the next read asks for the first missing byte, with a window of its own. Nothing for a store that hasn't failed.
    func revive() {
        lock.withLock {
            if case .network = failure { failure = nil }
            isBrokenOff = false
        }
        queue.async {
            self.droppedAt = nil
            self.attempts = 0
        }
    }

    /// N94: the store starts over on `url`, another stream of the same song (a transcode from a time offset): what it
    /// held goes, and the new stream is fetched from its first byte. A dropped connection's tries (C68) go on counting
    /// from the first drop. Called by the song's one reader, between its reads.
    /// `fetches` false (N123): nothing is asked for until something is read.
    func restart(at url: URL, fetches: Bool = true) {
        let parked: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard descriptor >= 0, !isFile else { return [] }
            if case .closed? = failure { return [] }
            epoch += 1
            address = url
            ranges = []
            seededResume = 0
            total = nil
            isSequential = false
            isBrokenOff = false
            failure = nil
            _ = ftruncate(descriptor, 0)
            wanted = fetches ? 0 : nil
            return takeWaiters()
        }
        for waiter in parked { waiter.resume() }
        queue.async {
            self.pendingTry?.cancel()
            self.pendingTry = nil
            self.fetch?.task?.cancel()
            self.fetch = nil
            // N128: or what a read has asked for since (one woken above may have looked before this ran, and seen the
            // old request as its bytes on their way).
            if fetches { self.start(at: 0) } else { self.steer() }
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

    /// How many bytes of `range` are here.
    private func heldCount(in range: Range<Int64>) -> Int64 {
        ranges.reduce(0) { $0 + max(0, min($1.upperBound, range.upperBound) - max($1.lowerBound, range.lowerBound)) }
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
                    if Task.isCancelled || failure != nil || isBrokenOff || covering(offset) != nil || atEnd { return true }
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
            guard failure == nil, !isBrokenOff, !isFile, let place = wanted else { return nil }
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
            // In order with no ranges: everything comes from the one request.
            if lock.withLock({ isSequential || (fetch.isWhole && ignoresRanges) }) { return }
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
        // N123: too many requests for this song already: this one waits its turn.
        let pause = budget.wait(for: budgetKey)
        guard pause == 0 else {
            fetch = nil
            resumeAt = offset
            let item = DispatchWorkItem { [weak self] in
                guard let self, pendingTry != nil else { return }
                pendingTry = nil
                start(at: resumeAt)
            }
            pendingTry = item
            queue.asyncAfter(deadline: .now() + pause, execute: item)
            return
        }
        var timeout = retry.timeout
        if let droppedAt {
            // A new try lasts no longer than what's left of the window (but long enough for a handshake).
            timeout = min(retry.timeout, max(5, retry.window - now().timeIntervalSince(droppedAt)))
        }
        let (target, mine) = lock.withLock { () -> (URL, Int) in
            requestStarts.append(offset)
            return (address, epoch)
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        // Never compressed on the way (N123): its length and places would be the compressed answer's.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let next = ByteFetch(store: self, start: offset, generation: connections.generation, epoch: mine)
        fetch = next
        resumeAt = offset
        next.task = connections.start(request, handler: next)
    }

    fileprivate func received(_ response: URLResponse, for source: ByteFetch) -> URLSession.ResponseDisposition {
        guard source === fetch, lock.withLock({ source.epoch == epoch }) else { return .cancel }
        guard let http = response as? HTTPURLResponse else {
            fail(.refused("no HTTP answer"))
            return .cancel
        }
        if NetworkTrouble.gatewayStatuses.contains(http.statusCode) {
            // The gateway couldn't reach the server (C105): tried again as a dropped connection is, once
            // this answer's end comes.
            source.answeredByGateway = true
            return .cancel
        }
        if http.statusCode == 429 || (http.statusCode >= 500 && lock.withLock({ hasServed })) {
            // N123: asked too often, or an error of a server that has been sending this song: tried again within the
            // window, not before the server says.
            source.passingStatus = http.statusCode
            source.retryAfter = Self.retryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: now())
            return .cancel
        }
        if (200..<300).contains(http.statusCode), SongReply.isNotAudio(mimeType: http.mimeType) {
            // N88: the server's answer in place of the song (Navidrome's 200 with its JSON error for a file it
            // can't read). A failure of the song's own, not the network's, and not a format this engine doesn't read.
            fail(.refused("The server sent no audio (\(http.mimeType ?? "unknown"))"))
            return .cancel
        }
        var length: Int64?
        // Compressed all the same (N123): what arrives here is unpacked, the length and places given are not.
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        let isPacked = !encoding.isEmpty && encoding != "identity"
        if http.statusCode == 206 {
            // A part must say where it starts (the byte asked for) and the whole length (C49). One that leaves the length
            // open (`*`, N123) goes by the length known, or ends the song where it ends itself: no end was asked for.
            let place = http.value(forHTTPHeaderField: "Content-Range")
            length = FeedSession.total(contentRange: place, offset: source.start)
                ?? FeedSession.end(openContentRange: place, offset: source.start).flatMap { end in
                    let known = lock.withLock { total } ?? end
                    return end <= known ? known : nil
                }
            guard length != nil, !isPacked else {
                fail(.refused("a part without its place"))
                return .cancel
            }
            if source.start > 0 { lock.withLock { ignoresRanges = false } }
        } else if http.statusCode == 200 {
            if http.expectedContentLength <= 0 || isPacked {
                // N94: a transcode, in order with no length: taken as it comes when it's asked for as one.
                let taken = lock.withLock { () -> Bool in
                    guard mayBeSequential, total == nil else { return false }
                    isSequential = true
                    return true
                }
                guard taken else {
                    fail(.wholeOnly)
                    return .cancel
                }
            } else {
                length = http.expectedContentLength
            }
            // The whole song from its first byte, whatever was asked for.
            source.isWhole = true
            if source.start > 0 || http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "none" {
                lock.withLock { ignoresRanges = true }
            }
            source.start = 0
            source.head = 0
        } else {
            fail(.refused("HTTP \(http.statusCode)"))
            return .cancel
        }
        let seconds = http.value(forHTTPHeaderField: "X-Content-Duration").flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil }
        enum Check { case same, other, staleHead }
        let check = lock.withLock { () -> Check in
            if seconds != nil { serverSeconds = seconds }
            guard let length else { return .same }
            isSequential = false
            if let total, total != length {
                guard headUnchecked else { return .other }
                // N89: the head fetched ahead is of another file than the server's now. Nothing of it may be
                // read any more.
                ranges = []
                seededResume = 0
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
        var isTooLong = false
        var isNews = false
        let parked: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard descriptor >= 0, source.epoch == epoch else { return [] }
            if isSequential, source.head + Int64(data.count) > Self.sequentialLimit {
                isTooLong = true
                return []
            }
            hasServed = true
            let held = heldCount(in: source.head..<source.head + Int64(data.count))
            var at = source.head
            for region in data.regions {
                region.withUnsafeBytes { _ = pwrite(descriptor, $0.baseAddress, $0.count, at) }
                at += Int64(region.count)
            }
            add(source.head..<at)
            isNews = held < at - source.head
            source.received += at - source.head
            source.head = at
            if let answeredAt = source.answeredAt {
                let flowing = now().timeIntervalSince(answeredAt)
                if flowing > 0.05, source.received >= 16384 { bytesPerSecond = Double(source.received) / flowing }
            }
            // A sequential stream comes again from its start after a new try: it runs over what's here.
            // So does the whole song sent for a part of it (N123): asking after them would only bring it again, so the
            // one request goes on, unless nothing is missing after them.
            if !isSequential, let range = covering(at), range.upperBound > at {
                ranIntoKnownBytes = !source.isWhole || total.map { range.upperBound >= $0 } ?? false
            }
            return takeWaiters()
        }
        for waiter in parked { waiter.resume() }
        if isTooLong {
            fetch?.task?.cancel()
            fetch = nil
            fail(.refused("The stream is longer than \(Self.sequentialLimit >> 20) MB"))
            return
        }
        // Coming again: a later drop gets a window of its own. Not for bytes that were here (N123): a stream cut at the
        // same place each time would be fetched again for ever.
        if isNews {
            droppedAt = nil
            attempts = 0
        }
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
        guard source === fetch, lock.withLock({ source.epoch == epoch }) else { return }
        fetch = nil
        resumeAt = source.head
        if source.answeredByGateway {
            tryAgain(after: "the gateway couldn't reach the server")
            return
        }
        if let status = source.passingStatus {
            tryAgain(after: "HTTP \(status)", isAnswered: true, notBefore: source.retryAfter)
            return
        }
        enum Sequential { case no, ended, dropped, again }
        let sequential = lock.withLock { () -> Sequential in
            guard isSequential, total == nil else { return .no }
            if error == nil {
                // Its end: now its length is known (what an earlier try brought may go further, N123).
                total = max(source.head, covering(0)?.upperBound ?? 0)
                return .ended
            }
            return dropsToReader && NetworkTrouble.isNetwork(error!) ? .dropped : .again
        }
        switch sequential {
        case .no:
            break
        case .ended:
            wake()
            return
        case .dropped:
            let parked = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                isBrokenOff = true
                return takeWaiters()
            }
            for waiter in parked { waiter.resume() }
            return
        case .again:
            // C68's tries: the stream again from its first byte (no ranges), over what's here.
            if NetworkTrouble.isNetwork(error!) { tryAgain(after: error!.localizedDescription) } else { fail(.refused(error!.localizedDescription)) }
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
    /// `isAnswered` (N123): the server answered, so the connection is fine and a new session changes nothing.
    /// `notBefore`: its own wait in seconds (`Retry-After`), kept to within the window.
    private func tryAgain(after message: String, isAnswered: Bool = false, notBefore: TimeInterval? = nil) {
        let moment = now()
        let since = droppedAt ?? moment
        droppedAt = since
        let elapsed = moment.timeIntervalSince(since)
        guard elapsed < retry.window else {
            // With nobody waiting for the missing bytes the fetching only stops: the read that needs them
            // asks again then, with a window of its own.
            // N128: told by the reads under way, not by who is parked. A reader woken by this try's answer and not yet
            // parked again counted as nobody: with its look already taken (the request was still there) it then parked
            // with no try, no failure and nothing to wake it, for ever; with its look still to come it got a new window,
            // and another after that.
            if lock.withLock({ reading == 0 }) {
                droppedAt = nil
                attempts = 0
            } else {
                fail(.network(message))
            }
            return
        }
        let generation = connections.generation
        let wait = min(max(retry.wait(before: attempts), notBefore ?? 0), retry.window - elapsed)
        attempts += 1
        let item = DispatchWorkItem { [weak self] in self?.tryNow(ifStill: isAnswered ? nil : generation) }
        pendingTry = item
        queue.asyncAfter(deadline: .now() + wait, execute: item)
        if !isAnswered {
            connections.whenRenewed { [weak self] in
                guard let self else { return }
                self.queue.async { self.tryNow(ifStill: generation) }
            }
        }
        // Readers look again: one that asks elsewhere moves the try there.
        wake()
    }

    /// `Retry-After`: seconds, or a date.
    static func retryAfter(_ text: String?, now: Date) -> TimeInterval? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = TimeInterval(text) { return seconds.isFinite && seconds > 0 ? seconds : nil }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.timeZone = TimeZone(identifier: "GMT")
        reader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return reader.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    private func tryNow(ifStill generation: Int?) {
        guard let item = pendingTry else { return }
        item.cancel()
        pendingTry = nil
        // Not on the session the connection dropped on: its other connections may be as dead.
        if let generation { connections.renew(ifStill: generation) }
        start(at: resumeAt)
    }
}

/// The most requests one song gets, whatever its server does (N123): a burst (seeks, a FLAC's search for its place),
/// then one each `interval`. Shared by every store of the song (each load makes one), so loading it again buys nothing.
final class RequestBudget: @unchecked Sendable {
    /// At most 120 in a song's first minute and 60 in each after.
    static let shared = RequestBudget(burst: 60, interval: 1)

    let burst: Double
    let interval: TimeInterval
    private let lock = NSLock()
    private var spent: [String: (left: Double, at: TimeInterval)] = [:]

    init(burst: Int, interval: TimeInterval) {
        self.burst = Double(burst)
        self.interval = interval
    }

    /// 0: the request may go, and is counted. Else how long to wait before asking here again.
    func wait(for key: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        lock.withLock {
            func left(_ entry: (left: Double, at: TimeInterval)) -> Double { min(burst, entry.left + (now - entry.at) / interval) }
            if spent.count > 200 { spent = spent.filter { left($0.value) < burst } }
            let current = spent[key].map(left) ?? burst
            guard current >= 1 else { return max(0.001, (1 - current) * interval) }
            spent[key] = (current - 1, now)
            return 0
        }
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
    /// N123: the whole song from its first byte, whatever was asked for: everything comes from this one request.
    var isWhole = false
    /// N123: an error worth another try (429, or a 5xx after bytes of the song), and the server's wait for it.
    var passingStatus: Int?
    var retryAfter: TimeInterval?
    let generation: Int
    /// The store's restart it was made for (N94).
    let epoch: Int

    init(store: SongBytes, start: Int64, generation: Int, epoch: Int) {
        self.store = store
        self.start = start
        head = start
        self.generation = generation
        self.epoch = epoch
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
