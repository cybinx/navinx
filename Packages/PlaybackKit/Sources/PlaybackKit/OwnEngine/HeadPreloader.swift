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

/// How many bytes a song's head takes (N89): its bit rate for that many seconds, plus room for the file's
/// header and embedded cover art (about half of a 5 s head in the library measured), capped for hi-res.
enum HeadSize {
    static let headerRoom: Int64 = 512 << 10
    static let cap: Int64 = (5 << 20) / 2
    /// When the song says nothing of its rate: about a CD-quality FLAC's.
    static let usualKbps = 1_000

    /// Nil when the song is no bigger than its head would be: that's the whole song, not a head.
    static func bytes(for song: Song, seconds: Double) -> Int64? {
        var kbps = song.bitRate ?? 0
        if kbps <= 0, let size = song.size, let duration = song.duration, size > 0, duration > 0 {
            kbps = Int(Int64(size) * 8 / 1000 / Int64(duration))
        }
        if kbps <= 0 { kbps = usualKbps }
        let bytes = min(Int64(Double(kbps) * 1000 / 8 * seconds) + headerRoom, cap)
        if let size = song.size, size > 0, Int64(size) <= bytes { return nil }
        return bytes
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
    /// (downloaded, transcoded, not FLAC, crossfade on, no server).
    var streamURL: @MainActor (Song) -> URL? = { _ in nil }

    nonisolated struct Item: Equatable, Sendable {
        var song: Song
        var url: URL
        var bytes: Int64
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
                      let bytes = HeadSize.bytes(for: song, seconds: allowance.headSeconds) else { continue }
                out.append(Item(song: song, url: url, bytes: bytes, place: place, unmeteredOnly: allowance.unmeteredOnly))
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
                let head = try await fetcher.fetch(item.url, bytes: item.bytes, unmeteredOnly: item.unmeteredOnly)
                // A length other than the library's: the file changed or the server answers otherwise.
                if let size = item.song.size, size > 0, Int64(size) != head.total {
                    outcome = .refused
                } else {
                    heads.keep(head, for: item.url)
                    outcome = .kept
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
    /// Not audio, an HTTP error, or the answer stopped short.
    case refused
}

protocol HeadFetching: Sendable {
    /// The first `bytes` of the song at `url`, and its whole length.
    func fetch(_ url: URL, bytes: Int64, unmeteredOnly: Bool) async throws -> SongHeads.Head
}

/// Fetches a head through the app's own session (`FeedSession`: the device's certificate, HTTP/3 and the
/// knock where a server takes them, N79's lesson), never `URLSession.shared`.
final class FeedHeadFetcher: HeadFetching {
    private let connections: any FeedConnections

    init(connections: any FeedConnections = FeedSession.shared) {
        self.connections = connections
    }

    func fetch(_ url: URL, bytes: Int64, unmeteredOnly: Bool) async throws -> SongHeads.Head {
        let job = HeadJob(limit: bytes)
        let connections = connections
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                StreamFeeder.queue.async {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
                    request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
                    // Never in Low Data Mode; on Wi-Fi's rule, never over an expensive path either.
                    request.allowsConstrainedNetworkAccess = false
                    if unmeteredOnly { request.allowsExpensiveNetworkAccess = false }
                    job.begin(continuation) { connections.start(request, handler: job) }
                }
            }
        } onCancel: {
            StreamFeeder.queue.async { job.cancel() }
        }
    }
}

/// One head's request; its state is touched on the feed's queue only.
private final class HeadJob: FeedTaskHandler, @unchecked Sendable {
    let limit: Int64
    private var continuation: CheckedContinuation<SongHeads.Head, any Error>?
    private var task: (any FeedTask)?
    private var data = Data()
    private var total: Int64?
    private var isOver = false

    /// A preload's answers say nothing of the server's health (C73's watch).
    var reportsAnswers: Bool { false }

    init(limit: Int64) {
        self.limit = limit
    }

    func begin(_ continuation: CheckedContinuation<SongHeads.Head, any Error>, start: () -> any FeedTask) {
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
              let length = StreamFeeder.total(contentRange: http.value(forHTTPHeaderField: "Content-Range"), offset: 0) else {
            end(.failure(HeadFetchError.noRanges))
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
        if error == nil, let total, Int64(data.count) == min(limit, total) {
            finish()
        } else {
            end(.failure(HeadFetchError.refused))
        }
    }

    private func finish() {
        guard let total else { return end(.failure(HeadFetchError.refused)) }
        end(.success(SongHeads.Head(bytes: data, total: total)))
    }

    private func end(_ result: Result<SongHeads.Head, any Error>) {
        guard !isOver else { return }
        isOver = true
        task?.cancel()
        task = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
