import Foundation

/// Streamed songs the engine can't play as they are: fragmented MPEG-4 (N98, D383: no packet table up front, so no
/// length or seeks from a stream), and since N97 any other the engine gave back (a codec it doesn't have, damage).
/// Such a song is asked from the server as a transcode (D380's way); this remembers the verdict for the session, so a
/// replay, a seek, or the song lined up next again goes straight to the transcode with no failed open first.
///
/// Noted where the bytes first show it: the open (`MP4Layout`), a head fetched ahead (`FeedHeadFetcher`), or the
/// engine giving the song back (`PlayerModel.standIn`). Kept by the song's server address and `id`, not by its whole
/// address: the login in a stream address changes with every request (a fresh salt), and the quality asked for
/// doesn't change the file.
final class TranscodeOnlySongs: @unchecked Sendable {
    static let shared = TranscodeOnlySongs()

    /// The most songs kept; past it the list starts over (a song then costs one failed open again).
    static let limit = 2000

    private let lock = NSLock()
    private var keys: Set<String> = []

    /// `url` (a stream address) is a song only the server's transcode plays.
    func note(_ url: URL) {
        guard let key = Self.key(url) else { return }
        let isNew = lock.withLock {
            if keys.count >= Self.limit { keys.removeAll() }
            return keys.insert(key).inserted
        }
        if isNew { PlaybackLog.log.notice("own engine: a song is asked from the server as a transcode from now on") }
    }

    func contains(_ url: URL) -> Bool {
        guard let key = Self.key(url) else { return false }
        return lock.withLock { keys.contains(key) }
    }

    /// Tests: everything forgotten.
    func forgetAll() {
        lock.withLock { keys.removeAll() }
    }

    /// The server's stream address without its query, and the song's `id`; nil for a file or an address with no `id`.
    static func key(_ url: URL) -> String? {
        guard !url.isFileURL, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        guard let base = components.string else { return nil }
        return base + "#" + id
    }
}
