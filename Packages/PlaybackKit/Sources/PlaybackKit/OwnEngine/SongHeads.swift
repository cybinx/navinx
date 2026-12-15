import Foundation
import Synchronization

/// The first seconds of songs fetched ahead for Navinx's own engine (N89, D368): a song the listener is
/// likely to start next (the queue's next songs, the first rows of an open album or playlist, a Home mix's
/// first song) has its head on disk, so its sound starts from here while the rest is fetched.
///
/// Kept in `Caches/Preload/<profile>/<songID>-<quality>`, one folder per server and account (the player's
/// profile), at most 50 MB in all (the least recently used go first) and none older than `maxAge`.
/// Wiped on a sign-out, a server switch and Settings' Clear All Cache. A head is never a playable song by
/// itself: it only ever seeds the stream of the same song (`SongBytes`), which checks it against the server's
/// length and throws it away when they differ.
public final class SongHeads: Sendable {
    public static let shared = SongHeads(root: URL.cachesDirectory.appending(path: "Preload", directoryHint: .isDirectory))

    /// A head on disk: its bytes from the song's first, and the song's whole length then.
    struct Head: Equatable, Sendable {
        var bytes: Data
        var total: Int64
    }

    static let standardLimit: Int64 = 50 << 20
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// The file's first bytes: a tag, then the song's whole length (8 bytes, big-endian), then the head.
    private static let tag = Data("NXH1".utf8)

    let root: URL
    let limit: Int64
    private let now: @Sendable () -> Date
    /// The active profile's folder name; nil (signed out, tests) means no head is read or kept.
    private let scope = Mutex<String?>(nil)
    private let lock = NSLock()

    init(root: URL, limit: Int64 = standardLimit, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.limit = limit
        self.now = now
    }

    /// The player's server and account (its profile): heads are read and kept in its folder.
    func use(profile: String?) {
        scope.withLock { $0 = profile.map(Self.fileName) }
    }

    // MARK: Reading

    /// The head kept for the stream `url` points at (same song, same quality), if any. Marks it used.
    func head(for url: URL) -> Head? {
        guard let file = file(for: url) else { return nil }
        return lock.withLock {
            guard let data = try? Data(contentsOf: file), let head = Self.decode(data) else { return nil }
            if isOld(file) {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
            return head
        }
    }

    func has(_ url: URL) -> Bool {
        guard let file = file(for: url) else { return false }
        return lock.withLock { FileManager.default.fileExists(atPath: file.path) && !isOld(file) }
    }

    // MARK: Writing

    /// Keeps `head` for `url`'s song, then trims the store to its limit.
    func keep(_ head: Head, for url: URL) {
        guard let file = file(for: url), head.bytes.count > 0, Int64(head.bytes.count) < head.total else { return }
        lock.withLock {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Self.tag
            withUnsafeBytes(of: UInt64(head.total).bigEndian) { data.append(contentsOf: $0) }
            data.append(head.bytes)
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: file.path)
            trim()
        }
    }

    /// A head that didn't match the server's song: gone.
    func discard(for url: URL) {
        guard let file = file(for: url) else { return }
        lock.withLock { try? FileManager.default.removeItem(at: file) }
    }

    /// Every head of every server and account.
    public func wipe() {
        lock.withLock { try? FileManager.default.removeItem(at: root) }
    }

    /// What the heads take on disk (Settings › Storage's total).
    public var diskUsage: Int64 {
        lock.withLock { files().reduce(0) { $0 + $1.size } }
    }

    // MARK: Inside

    private struct Kept {
        var url: URL
        var size: Int64
        var used: Date
    }

    /// Call with the lock held: what's too old goes, then the least recently used until under the limit.
    private func trim() {
        var kept = files()
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        for file in kept where file.used < cutoff { try? FileManager.default.removeItem(at: file.url) }
        kept.removeAll { $0.used < cutoff }
        var total = kept.reduce(0) { $0 + $1.size }
        for file in kept.sorted(by: { $0.used < $1.used }) where total > limit {
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    private func files() -> [Kept] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        var out: [Kept] = []
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            out.append(Kept(url: url, size: Int64(values.fileSize ?? 0), used: values.contentModificationDate ?? .distantPast))
        }
        return out
    }

    private func isOld(_ file: URL) -> Bool {
        let used = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return now().timeIntervalSince(used) > Self.maxAge
    }

    private func file(for url: URL) -> URL? {
        guard let folder = scope.withLock({ $0 }), let name = Self.name(for: url) else { return nil }
        return root.appending(path: folder, directoryHint: .isDirectory).appending(path: name)
    }

    /// `<songID>-<quality>` from a stream address: the song's `id` and how it's asked for (`format`,
    /// `maxBitRate`); the login in the address changes with every request and isn't part of it.
    static func name(for url: URL) -> String? {
        guard !url.isFileURL, ["stream", "stream.view"].contains(url.lastPathComponent),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value, !id.isEmpty else { return nil }
        let format = items.first { $0.name == "format" }?.value.flatMap { $0.isEmpty ? nil : $0 } ?? "orig"
        let rate = items.first { $0.name == "maxBitRate" }?.value.flatMap(Int.init).flatMap { $0 > 0 ? "-\($0)" : nil } ?? ""
        return fileName("\(id)-\(format)\(rate)")
    }

    /// Letters, digits, `-`, `_` and `.` kept; anything else as `%XX`.
    private static func fileName(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let out = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        return out.hasPrefix(".") ? "%2E" + out.dropFirst() : out
    }

    private static func decode(_ data: Data) -> Head? {
        guard data.count > tag.count + 8, data.prefix(tag.count) == tag else { return nil }
        let total = data.dropFirst(tag.count).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let bytes = Data(data.dropFirst(tag.count + 8))
        guard total > 0, Int64(bytes.count) < Int64(total) else { return nil }
        return Head(bytes: bytes, total: Int64(total))
    }
}
