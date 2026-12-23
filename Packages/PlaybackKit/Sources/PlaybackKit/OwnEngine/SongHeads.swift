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

    /// A head on disk: the song's bytes kept, each part at its place, and the song's whole length then. Its first
    /// part is the song's start (N89); since N96 a part may follow it: the rest of the start past a large header
    /// (an MP3's tags, an M4A's front `moov`, a FLAC's pictures), or an M4A's tail from where its audio ends (its
    /// `moov` at the end), so a preloaded start needs no request before its first sound.
    struct Head: Equatable, Sendable {
        struct Part: Equatable, Sendable {
            var offset: Int64
            var bytes: Data

            var end: Int64 { offset + Int64(bytes.count) }
        }

        /// In order of place, none overlapping.
        var parts: [Part]
        var total: Int64

        init(parts: [Part], total: Int64) {
            self.parts = parts
            self.total = total
        }

        /// The song's first bytes only (N89's head).
        init(bytes: Data, total: Int64) {
            self.init(parts: [Part(offset: 0, bytes: bytes)], total: total)
        }

        /// How many of the song's bytes it holds.
        var length: Int64 { parts.reduce(0) { $0 + Int64($1.bytes.count) } }

        /// Where the song's stream goes on from: the end of the last part short of the song's end (an M4A's tail
        /// reaches it, and the cover between an MP3's tags and its audio is never needed).
        var resume: Int64 { parts.last { $0.end < total }?.end ?? parts.first?.end ?? 0 }

        /// Parts in order, starting at the song's first byte, none empty, overlapping or past its end.
        var isWellFormed: Bool {
            guard parts.first?.offset == 0, total > 0 else { return false }
            var end: Int64 = 0
            for part in parts {
                guard !part.bytes.isEmpty, part.offset >= end, part.end <= total else { return false }
                end = part.end
            }
            return length < total
        }
    }

    static let standardLimit: Int64 = 50 << 20
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// N89's file: a tag, then the song's whole length (8 bytes, big-endian), then the head (the song's first bytes).
    private static let firstTag = Data("NXH1".utf8)
    /// N96's file: a tag, the song's whole length, the number of parts (4 bytes), then each part's place and
    /// length (8 bytes each) and its bytes. All big-endian.
    private static let tag = Data("NXH2".utf8)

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
        guard let file = file(for: url), head.isWellFormed else { return }
        lock.withLock {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Self.encode(head).write(to: file, options: .atomic)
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

    static func encode(_ head: Head) -> Data {
        var data = tag
        func append<Number: FixedWidthInteger>(_ number: Number) {
            withUnsafeBytes(of: number.bigEndian) { data.append(contentsOf: $0) }
        }
        append(UInt64(head.total))
        append(UInt32(head.parts.count))
        for part in head.parts {
            append(UInt64(part.offset))
            append(UInt64(part.bytes.count))
            data.append(part.bytes)
        }
        return data
    }

    /// N96's file, or N89's (a head kept by 1.1.2 reads as its one part).
    static func decode(_ data: Data) -> Head? {
        var at = data.startIndex
        func number(_ width: Int) -> UInt64? {
            guard data.endIndex - at >= width else { return nil }
            defer { at += width }
            return data[at..<(at + width)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }
        let head: Head
        if data.prefix(firstTag.count) == firstTag {
            at += firstTag.count
            guard let total = number(8) else { return nil }
            head = Head(bytes: Data(data[at...]), total: Int64(clamping: total))
        } else if data.prefix(tag.count) == tag {
            at += tag.count
            guard let total = number(8), let count = number(4), count <= 16 else { return nil }
            var parts: [Head.Part] = []
            for _ in 0..<count {
                guard let offset = number(8), let length = number(8), UInt64(data.endIndex - at) >= length else { return nil }
                parts.append(Head.Part(offset: Int64(clamping: offset), bytes: Data(data[at..<(at + Int(length))])))
                at += Int(length)
            }
            head = Head(parts: parts, total: Int64(clamping: total))
        } else {
            return nil
        }
        return head.isWellFormed ? head : nil
    }
}
