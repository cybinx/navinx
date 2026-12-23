import Foundation
import SubsonicKit

/// The network as preloading sees it (N89, D368), handed in by the app.
public struct PreloadNetwork: Sendable, Equatable {
    public var isConnected: Bool
    /// Wi-Fi or a cable, neither expensive nor constrained (the app's `allowsAutomaticDownloads`).
    public var isUnmetered: Bool
    /// Low Data Mode.
    public var isConstrained: Bool
    public var isLowPower: Bool
    /// The system rates the link's quality as minimal.
    public var isLinkMinimal: Bool

    public init(isConnected: Bool, isUnmetered: Bool, isConstrained: Bool, isLowPower: Bool, isLinkMinimal: Bool) {
        self.isConnected = isConnected
        self.isUnmetered = isUnmetered
        self.isConstrained = isConstrained
        self.isLowPower = isLowPower
        self.isLinkMinimal = isLinkMinimal
    }

    public static let offline = PreloadNetwork(
        isConnected: false, isUnmetered: false, isConstrained: false, isLowPower: false, isLinkMinimal: false
    )
}

/// How much is fetched ahead on the network there is (N89, D368).
struct PreloadAllowance: Sendable, Equatable {
    /// How many of the queue's next songs.
    var queueSongs: Int
    var headSeconds: Double
    /// An open album's or playlist's first rows, and Home's mixes.
    var pagesAndHome: Bool
    /// Its requests may not go over an expensive path (the system holds them back instead).
    var unmeteredOnly: Bool

    static let none = PreloadAllowance(queueSongs: 0, headSeconds: 0, pagesAndHome: false, unmeteredOnly: true)
    /// Wi-Fi or a cable.
    static let full = PreloadAllowance(queueSongs: 2, headSeconds: 5, pagesAndHome: true, unmeteredOnly: true)
    /// Mobile data (or another expensive path): only the queue's next song, a shorter head.
    static let mobile = PreloadAllowance(queueSongs: 1, headSeconds: 2, pagesAndHome: false, unmeteredOnly: false)

    /// Nothing offline, in Low Data Mode, in Low Power Mode or on a minimal link.
    static func on(_ network: PreloadNetwork) -> PreloadAllowance {
        guard network.isConnected, !network.isConstrained, !network.isLowPower, !network.isLinkMinimal else { return .none }
        return network.isUnmetered ? .full : .mobile
    }
}

/// How a song's head is fetched (N96): its first request, then (from what that shows) the rest of its header,
/// the audio past it and an M4A's tail (`HeadSize.rest`).
struct HeadPlan: Equatable, Sendable {
    /// The first request's bytes, from the song's first.
    var first: Int64
    /// The audio the head should hold past where the audio starts.
    var audio: Int64
    /// What the server's listing says the song is; nil: the first request alone (N89's head).
    var container: AudioContainer?
}

/// How many bytes a song's head takes (N89): its bit rate for that many seconds, plus room for the file's
/// header and embedded cover art (about half of a 5 s head in the library measured), capped for hi-res.
/// N96: every untouched format. PCM's rate is its sample rate × channels × bytes a sample where the listing
/// gives them. After the first request the head is made to reach the audio's start plus that many seconds where
/// the header was longer than the room (an MP3's or FLAC's cover skipped, an M4A's front `moov` kept whole), and an
/// M4A with its `moov` at the end keeps its tail.
enum HeadSize {
    static let headerRoom: Int64 = 512 << 10
    /// WAV, AIFF, CAF and raw AAC: a small header, unless their first bytes show otherwise.
    static let smallHeaderRoom: Int64 = 64 << 10
    static let cap: Int64 = (5 << 20) / 2
    /// When the song says nothing of its rate: about a CD-quality FLAC's.
    static let usualKbps = 1_000
    /// The furthest a head reaches from the song's start to hold the whole of a header that's read through
    /// (an M4A's front `moov` and its padding, a PCM file's chunks).
    static let reachLimit: Int64 = 4 << 20
    /// The largest M4A tail kept (the `moov` with its cover; 130–564 KB in the library measured, N96).
    static let tailLimit: Int64 = 2 << 20
    /// What's kept of the start before a skipped cover (an MP3's tag headers are all that's read there).
    static let skippedStartKept: Int64 = 16 << 10

    /// Nil when the song is no bigger than its head would be: that's the whole song, not a head.
    static func plan(for song: Song, seconds: Double) -> HeadPlan? {
        let container = AudioContainer.named(suffix: song.suffix, contentType: song.contentType)
        var audio: Int64
        if [.wave, .aiff, .caf].contains(container), let rate = song.samplingRate, let channels = song.channelCount,
           let bits = song.bitDepth, rate > 0, channels > 0, bits > 0 {
            audio = Int64(Double(rate * channels * ((bits + 7) / 8)) * seconds)
        } else {
            var kbps = song.bitRate ?? 0
            if kbps <= 0, let size = song.size, let duration = song.duration, size > 0, duration > 0 {
                kbps = Int(Int64(size) * 8 / 1000 / Int64(duration))
            }
            if kbps <= 0 { kbps = usualKbps }
            audio = Int64(Double(kbps) * 1000 / 8 * seconds)
        }
        let room = [.wave, .aiff, .caf, .adts].contains(container) ? smallHeaderRoom : headerRoom
        let first = min(audio + room, cap)
        audio = min(audio, cap - headerRoom)
        if let size = song.size, size > 0, Int64(size) <= first { return nil }
        return HeadPlan(first: first, audio: audio, container: container)
    }

    /// N89's head size: the first request's.
    static func bytes(for song: Song, seconds: Double) -> Int64? {
        plan(for: song, seconds: seconds)?.first
    }

    /// What else a head needs after its first request brought `start` (N96): how much of `start` to keep, and
    /// the ranges to fetch, in order. Nil: no head for this song (a fragmented MP4, which the own engine
    /// doesn't read).
    static func rest(of plan: HeadPlan, start: Data, total: Int64) -> (keep: Int64, more: [Range<Int64>])? {
        var keep = Int64(start.count)
        guard let container = plan.container, keep < total else { return (keep, []) }
        let found = HeadLayout.read(start, total: total, container: container)
        if found.isFragmented { return nil }
        var more: [Range<Int64>] = []
        if let audio = found.audioStart {
            let wanted = min(audio + plan.audio, total)
            if wanted > keep {
                if found.skipsToAudio, audio > keep {
                    // The cover between is never read: only the audio is fetched, and the start's tag headers kept.
                    if container == .mp3 || container == .adts { keep = min(keep, max(found.readBefore, skippedStartKept)) }
                    more.append(audio..<wanted)
                } else if wanted <= reachLimit {
                    more.append(keep..<wanted)
                }
            }
        }
        if let tail = found.tail, Int64(tail.count) <= tailLimit, tail.lowerBound >= (more.last?.upperBound ?? keep) {
            more.append(tail)
        }
        // A head is never the whole song.
        let held = more.reduce(keep) { $0 + Int64($1.count) }
        if held >= total { more.removeAll { $0.upperBound == total } }
        return (keep, more)
    }
}

/// Where a preloaded song was asked from, in the order they go.
public enum PreloadPlace: Int, CaseIterable, Sendable, Comparable {
    /// The queue's next songs (N88's order: the user's queue first).
    case queue
    /// An open album's or playlist's first rows.
    case page
    /// The first song of each Home mix in sight.
    case home

    public static func < (left: PreloadPlace, right: PreloadPlace) -> Bool { left.rawValue < right.rawValue }

    /// How many songs at most from each place.
    var limit: Int {
        switch self {
        case .queue: 2
        case .page: 3
        case .home: 8
        }
    }
}

/// Fetches the heads of songs the listener is likely to start next, for Navinx's own engine (N89, D368):
/// at most two at a time, none while the current song is still loading, each kept in `SongHeads`.
/// Only songs the own engine plays as a stream are asked for (the player decides, `streamURL`).
@MainActor
public final class HeadPreloader {
    /// The network now; the app hands in its monitor's. Offline until it does.
    public var network: @MainActor () -> PreloadNetwork = { .offline }
    /// The stream address the own engine would play `song` from; nil for a song it wouldn't stream
    /// (downloaded, transcoded, a format it doesn't read, no server).
    var streamURL: @MainActor (Song) -> URL? = { _ in nil }

    nonisolated struct Item: Equatable, Sendable {
        var song: Song
        var url: URL
        var plan: HeadPlan
        var place: PreloadPlace
        var unmeteredOnly: Bool
    }

    nonisolated static let atOnce = 2

    private let heads: SongHeads
    private let fetcher: any HeadFetching
    private var wanted: [PreloadPlace: [Song]] = [:]
    private var running: [String: (task: Task<Void, Never>, place: PreloadPlace)] = [:]
    private var isHeld = false
    /// Songs whose head couldn't be fetched: not asked again until the network or the server changes (so a
    /// request the system holds back, or a dead spot, never turns into a loop).
    private var refusedIDs: Set<String> = []
    /// The server doesn't answer byte ranges (no 206 with a length): nothing more is asked of it.
    private var serverRefusesRanges = false

    init(heads: SongHeads = .shared, fetcher: any HeadFetching = FeedHeadFetcher()) {
        self.heads = heads
        self.fetcher = fetcher
    }

    /// What's fetching, by song ID (tests).
    var runningIDs: Set<String> { Set(running.keys) }

    // MARK: Asked for

    /// The songs wanted from `place` now, in order, replacing what it wanted before.
    public func want(_ songs: [Song], from place: PreloadPlace) {
        let songs = Array(songs.prefix(place.limit))
        guard wanted[place]?.map(\.id) != songs.map(\.id) else { return }
        wanted[place] = songs
        pump()
    }

    /// Nothing more from `place` (its page was left): what's fetching for it stops.
    public func drop(_ place: PreloadPlace) {
        guard wanted[place] != nil else { return }
        wanted[place] = nil
        pump()
    }

    /// The network changed: what's allowed is weighed again, and songs that failed are tried again.
    public func networkChanged() {
        refusedIDs = []
        pump()
    }

    /// While the current song is still loading nothing new starts.
    func hold(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        if !held { pump() }
    }

    /// The server or account changed, or it signed out: everything stops and is forgotten.
    func reset() {
        for job in running.values { job.task.cancel() }
        running = [:]
        wanted = [:]
        refusedIDs = []
        serverRefusesRanges = false
    }

    // MARK: Choosing

    /// What should be fetching now, in order: the queue's, then (where the network allows) the page's and
    /// Home's; only songs the own engine would stream, with no head kept yet and not refused before.
    nonisolated static func plan(
        wanted: [PreloadPlace: [Song]], allowance: PreloadAllowance, refused: Set<String>,
        streamURL: (Song) -> URL?, hasHead: (URL) -> Bool
    ) -> [Item] {
        var out: [Item] = []
        var seen: Set<String> = []
        for place in PreloadPlace.allCases {
            let songs = wanted[place] ?? []
            let allowed = place == .queue ? Array(songs.prefix(allowance.queueSongs)) : (allowance.pagesAndHome ? songs : [])
            for song in allowed where !seen.contains(song.id) && !refused.contains(song.id) {
                seen.insert(song.id)
                guard let url = streamURL(song), !hasHead(url),
                      let plan = HeadSize.plan(for: song, seconds: allowance.headSeconds) else { continue }
                out.append(Item(song: song, url: url, plan: plan, place: place, unmeteredOnly: allowance.unmeteredOnly))
            }
        }
        return out
    }

    private func pump() {
        let allowance = serverRefusesRanges ? .none : PreloadAllowance.on(network())
        let items = Self.plan(
            wanted: wanted, allowance: allowance, refused: refusedIDs,
            streamURL: streamURL, hasHead: heads.has
        )
        let planned = Set(items.map(\.song.id))
        // What's no longer wanted (the page left, the queue moved on, the network changed) stops.
        for (id, job) in running where !planned.contains(id) {
            job.task.cancel()
            running[id] = nil
        }
        guard !isHeld else { return }
        for item in items where running[item.song.id] == nil && running.count < Self.atOnce {
            start(item)
        }
    }

    private func start(_ item: Item) {
        let id = item.song.id
        let task = Task { [weak self, heads, fetcher] in
            let outcome: HeadFetchOutcome
            do {
                let head = try await fetcher.fetch(item.url, plan: item.plan, unmeteredOnly: item.unmeteredOnly)
                // A length other than the library's: the file changed or the server answers otherwise.
                if let size = item.song.size, size > 0, Int64(size) != head.total {
                    outcome = .refused
                } else {
                    heads.keep(head, for: item.url)
                    // One the store won't keep (the whole song, say) isn't asked for again.
                    outcome = heads.has(item.url) ? .kept : .refused
                }
            } catch let error as HeadFetchError where error == .noRanges {
                outcome = .noRanges
            } catch {
                outcome = Task.isCancelled ? .cancelled : .refused
            }
            self?.finished(id, outcome)
        }
        running[id] = (task, item.place)
    }

    private func finished(_ id: String, _ outcome: HeadFetchOutcome) {
        running[id] = nil
        switch outcome {
        case .kept, .cancelled: break
        case .refused: refusedIDs.insert(id)
        case .noRanges: serverRefusesRanges = true
        }
        pump()
    }
}

enum HeadFetchOutcome {
    case kept, refused, noRanges, cancelled
}

enum HeadFetchError: Error, Equatable {
    /// The server or a proxy doesn't answer a byte range with a part and the song's length.
    case noRanges
    /// Not audio, an HTTP error, the answer stopped short, another length between two requests, or a file the own
    /// engine doesn't read (a fragmented MP4).
    case refused
}

protocol HeadFetching: Sendable {
    /// The head of the song at `url` as `plan` says (N96: its first bytes, then what they show it needs), and
    /// the song's whole length.
    func fetch(_ url: URL, plan: HeadPlan, unmeteredOnly: Bool) async throws -> SongHeads.Head
}

/// Fetches a head through the app's own session (`FeedSession`: the device's certificate, HTTP/3 and the
/// knock where a server takes them, N79's lesson), never `URLSession.shared`.
final class FeedHeadFetcher: HeadFetching {
    private let connections: any FeedConnections

    init(connections: any FeedConnections = FeedSession.shared) {
        self.connections = connections
    }

    func fetch(_ url: URL, plan: HeadPlan, unmeteredOnly: Bool) async throws -> SongHeads.Head {
        let start = try await fetch(url, 0..<plan.first, unmeteredOnly: unmeteredOnly)
        guard let rest = HeadSize.rest(of: plan, start: start.bytes, total: start.total) else {
            // A fragmented MP4 (the only head refused by its bytes): the song is asked as a transcode from now on, so
            // its start needs no failed open first (N98, D383).
            TranscodeOnlySongs.shared.note(url)
            throw HeadFetchError.refused
        }
        var parts = [SongHeads.Head.Part(offset: 0, bytes: start.bytes.prefix(Int(rest.keep)))]
        for range in rest.more {
            let part = try await fetch(url, range, unmeteredOnly: unmeteredOnly)
            // The same file both times.
            guard part.total == start.total else { throw HeadFetchError.refused }
            if parts[parts.count - 1].end == range.lowerBound {
                parts[parts.count - 1].bytes.append(part.bytes)
            } else {
                parts.append(SongHeads.Head.Part(offset: range.lowerBound, bytes: part.bytes))
            }
        }
        return SongHeads.Head(parts: parts, total: start.total)
    }

    /// The song's bytes in `range` (fewer only where the song ends first), and its whole length.
    private func fetch(_ url: URL, _ range: Range<Int64>, unmeteredOnly: Bool) async throws -> (bytes: Data, total: Int64) {
        let job = HeadJob(offset: range.lowerBound, limit: Int64(range.count))
        let connections = connections
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                FeedSession.queue.async {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                    request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                    // Never in Low Data Mode; on Wi-Fi's rule, never over an expensive path either.
                    request.allowsConstrainedNetworkAccess = false
                    if unmeteredOnly { request.allowsExpensiveNetworkAccess = false }
                    job.begin(continuation) { connections.start(request, handler: job) }
                }
            }
        } onCancel: {
            FeedSession.queue.async { job.cancel() }
        }
    }
}

/// One request of a head; its state is touched on the feed's queue only.
private final class HeadJob: FeedTaskHandler, @unchecked Sendable {
    let offset: Int64
    let limit: Int64
    private var continuation: CheckedContinuation<(bytes: Data, total: Int64), any Error>?
    private var task: (any FeedTask)?
    private var data = Data()
    private var total: Int64?
    private var isOver = false

    /// A preload's answers say nothing of the server's health (C73's watch).
    var reportsAnswers: Bool { false }

    init(offset: Int64, limit: Int64) {
        self.offset = offset
        self.limit = limit
    }

    func begin(_ continuation: CheckedContinuation<(bytes: Data, total: Int64), any Error>, start: () -> any FeedTask) {
        guard !isOver else {
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        task = start()
    }

    func cancel() {
        end(.failure(CancellationError()))
    }

    func received(_ response: URLResponse) -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else {
            end(.failure(HeadFetchError.refused))
            return .cancel
        }
        guard (200..<300).contains(http.statusCode), !SongReply.isNotAudio(mimeType: http.mimeType) else {
            end(.failure(HeadFetchError.refused))
            return .cancel
        }
        guard http.statusCode == 206,
              let length = FeedSession.total(contentRange: http.value(forHTTPHeaderField: "Content-Range"), offset: offset) else {
            end(.failure(HeadFetchError.noRanges))
            return .cancel
        }
        guard offset < length else {
            end(.failure(HeadFetchError.refused))
            return .cancel
        }
        total = length
        return .allow
    }

    func received(_ part: Data) {
        guard !isOver else { return }
        data.append(part.prefix(Int(limit) - data.count))
        if Int64(data.count) >= limit { finish() }
    }

    func finished(_ error: (any Error)?) {
        guard !isOver else { return }
        if error == nil, let total, Int64(data.count) == min(limit, total - offset) {
            finish()
        } else {
            end(.failure(HeadFetchError.refused))
        }
    }

    private func finish() {
        guard let total else { return end(.failure(HeadFetchError.refused)) }
        end(.success((data, total)))
    }

    private func end(_ result: Result<(bytes: Data, total: Int64), any Error>) {
        guard !isOver else { return }
        isOver = true
        task?.cancel()
        task = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
