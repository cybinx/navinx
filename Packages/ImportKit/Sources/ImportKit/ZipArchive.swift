import Compression
import Foundation

/// A small reader for ZIP files (C75): the central directory, then stored or deflated entries through
/// Apple's Compression framework. Enough for Spotify's account data and zipped playlist files; no
/// writing, no encryption, no multi-disk archives. Every size it is told is checked against the file
/// and the `Limits` before anything is allocated, so a hostile file can't exhaust memory.
public struct ZipArchive: Sendable {
    public struct Limits: Sendable, Hashable {
        /// The archive itself (it is memory-mapped, not read in).
        public var archiveBytes: Int
        public var entryCount: Int
        /// One entry, unpacked.
        public var entryBytes: Int
        /// Everything one `read(where:)` unpacks.
        public var totalBytes: Int

        public init(archiveBytes: Int, entryCount: Int, entryBytes: Int, totalBytes: Int) {
            self.archiveBytes = archiveBytes
            self.entryCount = entryCount
            self.entryBytes = entryBytes
            self.totalBytes = totalBytes
        }

        /// Spotify's account data is a few megabytes; these leave room many times over.
        public static let standard = Limits(
            archiveBytes: 2 << 30,
            entryCount: 20_000,
            entryBytes: 64 << 20,
            totalBytes: 256 << 20
        )
    }

    public struct Entry: Sendable, Hashable {
        /// The path inside the archive, with `/` between folders.
        public let path: String
        public let method: UInt16
        public let flags: UInt16
        public let crc32: UInt32
        public let compressedSize: Int
        public let uncompressedSize: Int
        let localHeaderOffset: Int

        public var isDirectory: Bool { path.hasSuffix("/") }
        /// The last part of the path.
        public var fileName: String { path.split(separator: "/").last.map(String.init) ?? path }
    }

    public enum Failure: Error, Sendable, Hashable {
        /// Not a ZIP, or cut short (its directory at the end is missing or doesn't add up).
        case damaged
        /// Encrypted, split over several files, or packed with something other than deflate.
        case unsupported
        /// More entries, or a bigger entry, archive or total than the limits allow.
        case tooLarge
    }

    public let entries: [Entry]
    private let data: Data
    private let limits: Limits

    /// Opens the file at `url`, memory-mapped.
    public init(url: URL, limits: Limits = .standard) throws {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.archiveBytes else { throw Failure.tooLarge }
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped), limits: limits)
    }

    public init(data: Data, limits: Limits = .standard) throws {
        guard data.count <= limits.archiveBytes else { throw Failure.tooLarge }
        // Rebased, so offsets count from 0 whatever `data` is a slice of.
        let data = data.startIndex == 0 ? data : Data(data)
        self.data = data
        self.limits = limits
        entries = try Self.directory(of: data, limits: limits)
    }

    /// Unpacks the entries `include` picks, in the archive's order.
    public func read(where include: (Entry) -> Bool) throws -> [(entry: Entry, data: Data)] {
        var total = 0
        var found: [(entry: Entry, data: Data)] = []
        for entry in entries where !entry.isDirectory && include(entry) {
            total += entry.uncompressedSize
            guard total <= limits.totalBytes else { throw Failure.tooLarge }
            found.append((entry, try contents(of: entry)))
        }
        return found
    }

    /// One entry, unpacked and checked against its CRC.
    public func contents(of entry: Entry) throws -> Data {
        guard entry.uncompressedSize <= limits.entryBytes else { throw Failure.tooLarge }
        guard entry.flags & 0x0001 == 0 else { throw Failure.unsupported }
        let header = entry.localHeaderOffset
        guard let signature = data.uint32(at: header), signature == 0x0403_4B50,
              let nameLength = data.uint16(at: header + 26), let extraLength = data.uint16(at: header + 28)
        else { throw Failure.damaged }
        let start = header + 30 + Int(nameLength) + Int(extraLength)
        guard start <= data.count, entry.compressedSize <= data.count - start else { throw Failure.damaged }
        let packed = data[start ..< start + entry.compressedSize]

        let unpacked: Data
        switch entry.method {
        case 0:
            guard entry.compressedSize == entry.uncompressedSize else { throw Failure.damaged }
            unpacked = Data(packed)
        case 8:
            unpacked = try Self.inflate(packed, size: entry.uncompressedSize)
        default:
            throw Failure.unsupported
        }
        guard CRC32.checksum(unpacked) == entry.crc32 else { throw Failure.damaged }
        return unpacked
    }

    // MARK: - The central directory

    private static func directory(of data: Data, limits: Limits) throws -> [Entry] {
        guard let end = endRecord(in: data) else { throw Failure.damaged }
        guard let disk = data.uint16(at: end + 4), let directoryDisk = data.uint16(at: end + 6),
              var count = data.uint16(at: end + 10).map(Int.init),
              var size = data.uint32(at: end + 12).map(Int.init),
              var offset = data.uint32(at: end + 16).map(Int.init)
        else { throw Failure.damaged }
        guard disk == 0, directoryDisk == 0 else { throw Failure.unsupported }

        // ZIP64: the real numbers are in a second end record, found through the locator just before.
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF {
            let locator = end - 20
            guard locator >= 0, data.uint32(at: locator) == 0x0706_4B50,
                  let record = data.uint64(at: locator + 8).flatMap(Int.init(exactly:)),
                  data.uint32(at: record) == 0x0606_4B50,
                  let count64 = data.uint64(at: record + 32).flatMap(Int.init(exactly:)),
                  let size64 = data.uint64(at: record + 40).flatMap(Int.init(exactly:)),
                  let offset64 = data.uint64(at: record + 48).flatMap(Int.init(exactly:))
            else { throw Failure.damaged }
            (count, size, offset) = (count64, size64, offset64)
        }
        guard count <= limits.entryCount else { throw Failure.tooLarge }
        guard offset <= data.count, size <= data.count - offset else { throw Failure.damaged }

        var entries: [Entry] = []
        entries.reserveCapacity(count)
        var position = offset
        for _ in 0 ..< count {
            guard data.uint32(at: position) == 0x0201_4B50,
                  let flags = data.uint16(at: position + 8),
                  let method = data.uint16(at: position + 10),
                  let crc = data.uint32(at: position + 16),
                  let packed32 = data.uint32(at: position + 20),
                  let unpacked32 = data.uint32(at: position + 24),
                  let nameLength = data.uint16(at: position + 28).map(Int.init),
                  let extraLength = data.uint16(at: position + 30).map(Int.init),
                  let commentLength = data.uint16(at: position + 32).map(Int.init),
                  let local32 = data.uint32(at: position + 42)
            else { throw Failure.damaged }
            let nameStart = position + 46
            let extraStart = nameStart + nameLength
            let next = extraStart + extraLength + commentLength
            guard next <= data.count else { throw Failure.damaged }

            var packed = Int(packed32), unpacked = Int(unpacked32), local = Int(local32)
            if packed32 == 0xFFFF_FFFF || unpacked32 == 0xFFFF_FFFF || local32 == 0xFFFF_FFFF {
                guard let wide = zip64Sizes(
                    in: data[extraStart ..< extraStart + extraLength],
                    unpacked: unpacked32 == 0xFFFF_FFFF, packed: packed32 == 0xFFFF_FFFF, local: local32 == 0xFFFF_FFFF
                ) else { throw Failure.damaged }
                unpacked = wide.unpacked ?? unpacked
                packed = wide.packed ?? packed
                local = wide.local ?? local
            }
            let nameBytes = data[nameStart ..< extraStart]
            let path = String(data: nameBytes, encoding: .utf8) ?? String(data: nameBytes, encoding: .isoLatin1) ?? ""
            entries.append(Entry(
                path: path, method: method, flags: flags, crc32: crc,
                compressedSize: packed, uncompressedSize: unpacked, localHeaderOffset: local
            ))
            position = next
        }
        return entries
    }

    /// The end-of-directory record: 22 bytes, plus a comment of up to 64 KB, at the very end.
    private static func endRecord(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let lowest = max(0, data.count - 22 - 0xFFFF)
        var position = data.count - 22
        while position >= lowest {
            if data.uint32(at: position) == 0x0605_4B50 { return position }
            position -= 1
        }
        return nil
    }

    /// The ZIP64 extra field (0x0001): the eight-byte values, in this order, for those that overflowed.
    private static func zip64Sizes(in extra: Data, unpacked: Bool, packed: Bool, local: Bool) -> (unpacked: Int?, packed: Int?, local: Int?)? {
        let extra = Data(extra)
        var position = 0
        while position + 4 <= extra.count {
            guard let id = extra.uint16(at: position), let length = extra.uint16(at: position + 2).map(Int.init) else { return nil }
            let body = position + 4
            if id == 0x0001 {
                var cursor = body
                var values: [Int?] = []
                for wanted in [unpacked, packed, local] {
                    guard wanted else { values.append(nil); continue }
                    guard cursor + 8 <= body + length, let value = extra.uint64(at: cursor).flatMap(Int.init(exactly:)) else { return nil }
                    values.append(value)
                    cursor += 8
                }
                return (values[0], values[1], values[2])
            }
            position = body + length
        }
        return nil
    }

    // MARK: - Deflate

    /// Raw deflate (Compression's `COMPRESSION_ZLIB` is RFC 1951 without the zlib wrapper), into a
    /// buffer one byte larger than the size the directory gives, so a longer stream shows as damage.
    private static func inflate(_ packed: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        guard !packed.isEmpty else { throw Failure.damaged }
        var output = Data(count: size + 1)
        let written = output.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                compression_decode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                    source.bindMemory(to: UInt8.self).baseAddress!, packed.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        guard written == size else { throw Failure.damaged }
        output.removeLast()
        return output
    }
}

// MARK: - Bytes

extension Data {
    /// Little-endian reads that answer nil past the end instead of trapping. `self` starts at 0.
    func uint16(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        return UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32? {
        guard let low = uint16(at: offset), let high = uint16(at: offset + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }

    func uint64(at offset: Int) -> UInt64? {
        guard let low = uint32(at: offset), let high = uint32(at: offset + 4) else { return nil }
        return UInt64(low) | UInt64(high) << 32
    }
}

/// The ZIP's CRC-32 (IEEE 802.3, reflected), by table.
enum CRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { index in
        var value = UInt32(index)
        for _ in 0 ..< 8 {
            value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
