import CryptoKit
import Foundation
import Observation

/// A server's stand-in for a cover it can't give right now (N110). Navidrome answers `getCoverArt` with its
/// own disc picture and HTTP 200 when it has no cover, and also while it is still working one out or couldn't
/// read it that once; each size is answered on its own. Kept as the cover, it stayed for good at that size,
/// so one place showed the disc and the others the cover. It's shown, but never taken for the cover.
nonisolated enum CoverStandIn {
    /// Marks one kept in the cache, so offline and between launches it's still known for what it is.
    static let mark = "X-Stand-In"

    /// Navidrome's own two (albums and the rest, artists), by length then SHA-256: the same files since
    /// March 2025. Found by their bytes, since versions before 0.64 let them be kept and earlier builds did.
    private static let known: [Int: String] = [
        69_228: "273a4dbd61dfbb0a12d5d8ffe780eb7a3d4d000bc9771c5411cc70ae4dfa8a1f",
        546: "521259c652af6d43cb124876106258d93b6b6f7fbe7ad2c73e8345875afe4dcf",
    ]

    static func isKnown(_ body: Data) -> Bool {
        guard let digest = known[body.count] else { return false }
        return SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined() == digest
    }

    /// An answer's: known, or said to be one as Navidrome 0.64 does (a server's own picture in its place too):
    /// `no-store` alone and nothing to check it by later. Any more in the header, or a tag or date, is a
    /// server or a proxy that says so of every picture.
    static func isOne(_ body: Data, _ response: HTTPURLResponse) -> Bool {
        if response.value(forHTTPHeaderField: mark) != nil || isKnown(body) { return true }
        return response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() == "no-store"
            && response.value(forHTTPHeaderField: "ETag") == nil
            && response.value(forHTTPHeaderField: "Last-Modified") == nil
    }
}

/// The covers answered with a stand-in in this run: what was kept for each, and when to ask again. A first one
/// is asked for again by itself after each of `delays`, then only when shown again after `hold`, so an album
/// with no cover costs a few small requests an hour at most.
nonisolated final class StandInCovers: @unchecked Sendable {
    private struct Entry {
        var askedAt: Date
        var addresses: Set<URL> = []
        var pictures: Set<String> = []
        var retry: Task<Void, Never>?
    }

    /// The most covers waiting to be asked for again at once: a page of artists without pictures mustn't
    /// send a burst. The latest are the ones on screen.
    static let mostWaiting = 12

    private let delays: [Duration]
    private let hold: TimeInterval
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var waiting: [String] = []

    init(delays: [Duration] = [.seconds(10), .seconds(60)], hold: TimeInterval = 3600) {
        self.delays = delays
        self.hold = hold
    }

    /// Whether the stand-in kept at this address was the server's answer lately: shown with no request.
    func holds(_ cover: String, _ address: URL) -> Bool {
        lock.withLock {
            guard let entry = entries[cover] else { return false }
            return entry.addresses.contains(address) && Date.now.timeIntervalSince(entry.askedAt) < hold
        }
    }

    /// Whether the picture in memory is a stand-in's that is due to be asked for again.
    func isDue(_ cover: String) -> Bool {
        lock.withLock { entries[cover].map { Date.now.timeIntervalSince($0.askedAt) >= hold } ?? false }
    }

    /// The server answered with a stand-in at `address`. `ask` asks again and says whether the cover came.
    func note(_ cover: String, address: URL, ask: @escaping @Sendable () async -> Bool) {
        lock.withLock {
            let isNew = entries[cover] == nil
            entries[cover, default: Entry(askedAt: .now)].askedAt = .now
            entries[cover]?.addresses.insert(address)
            guard isNew, !delays.isEmpty else { return }
            if waiting.count >= Self.mostWaiting {
                // The one that gives way is asked for the next time it's shown.
                let oldest = waiting.removeFirst()
                entries[oldest]?.retry?.cancel()
                entries[oldest]?.askedAt = .distantPast
            }
            waiting.append(cover)
            entries[cover]?.retry = Task { [weak self, delays] in
                for delay in delays {
                    guard (try? await Task.sleep(for: delay)) != nil else { return }
                    if await ask() || Task.isCancelled { return }
                }
                self?.stopWaiting(cover)
            }
        }
    }

    /// A picture in memory made while this cover was a stand-in.
    func keeps(_ picture: String, for cover: String) {
        lock.withLock { _ = entries[cover]?.pictures.insert(picture) }
    }

    /// The cover came: what was kept in its place, to be dropped. Nil when it wasn't a stand-in.
    func arrived(_ cover: String) -> (addresses: Set<URL>, pictures: Set<String>)? {
        lock.withLock {
            guard let entry = entries.removeValue(forKey: cover) else { return nil }
            waiting.removeAll { $0 == cover }
            entry.retry?.cancel()
            return (entry.addresses, entry.pictures)
        }
    }

    func clear() {
        lock.withLock {
            for entry in entries.values { entry.retry?.cancel() }
            entries = [:]
            waiting = []
        }
    }

    private func stopWaiting(_ cover: String) {
        lock.withLock { waiting.removeAll { $0 == cover } }
    }
}

/// The covers that came after a stand-in was shown for them, by Subsonic ID: what shows one loads it again.
@MainActor
@Observable
public final class CoverArrivals {
    public static let shared = CoverArrivals()
    /// The same for what isn't a view (the lock screen, the car). Its object is the ID.
    public nonisolated static let notification = Notification.Name("CoverArrived")

    private var counts: [String: Int] = [:]

    public func count(_ coverArt: String?) -> Int {
        coverArt.flatMap { counts[$0] } ?? 0
    }

    func note(_ coverArt: String) {
        counts[coverArt, default: 0] += 1
        NotificationCenter.default.post(name: Self.notification, object: coverArt)
    }
}
