import Compression
import Foundation
@testable import ImportKit

/// Makes small ZIPs for the tests, stored or deflated, from made-up contents.
enum TestZip {
    struct File {
        var path: String
        var data: Data
        var deflated = false
    }

    static func make(_ files: [File], comment: String = "") -> Data {
        var archive = Data()
        var directory = Data()
        for file in files {
            let packed = file.deflated ? deflate(file.data) : file.data
            let crc = CRC32.checksum(file.data)
            let name = Data(file.path.utf8)
            let offset = UInt32(archive.count)

            archive.append(le32(0x0403_4B50))
            archive.append(le16(20)); archive.append(le16(0x0800)); archive.append(le16(file.deflated ? 8 : 0))
            archive.append(le16(0)); archive.append(le16(0))
            archive.append(le32(crc)); archive.append(le32(UInt32(packed.count))); archive.append(le32(UInt32(file.data.count)))
            archive.append(le16(UInt16(name.count))); archive.append(le16(0))
            archive.append(name)
            archive.append(packed)

            directory.append(le32(0x0201_4B50))
            directory.append(le16(20)); directory.append(le16(20)); directory.append(le16(0x0800)); directory.append(le16(file.deflated ? 8 : 0))
            directory.append(le16(0)); directory.append(le16(0))
            directory.append(le32(crc)); directory.append(le32(UInt32(packed.count))); directory.append(le32(UInt32(file.data.count)))
            directory.append(le16(UInt16(name.count))); directory.append(le16(0)); directory.append(le16(0))
            directory.append(le16(0)); directory.append(le16(0)); directory.append(le32(0))
            directory.append(le32(offset))
            directory.append(name)
        }
        let directoryOffset = UInt32(archive.count)
        archive.append(directory)
        let commentBytes = Data(comment.utf8)
        archive.append(le32(0x0605_4B50))
        archive.append(le16(0)); archive.append(le16(0))
        archive.append(le16(UInt16(files.count))); archive.append(le16(UInt16(files.count)))
        archive.append(le32(UInt32(directory.count))); archive.append(le32(directoryOffset))
        archive.append(le16(UInt16(commentBytes.count)))
        archive.append(commentBytes)
        return archive
    }

    /// Raw deflate, as a ZIP holds it.
    static func deflate(_ data: Data) -> Data {
        var output = Data(count: data.count + 1024)
        let written = output.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(
                    target.bindMemory(to: UInt8.self).baseAddress!, data.count + 1024,
                    source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB
                )
            }
        }
        return output.prefix(written)
    }

    private static func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    private static func le32(_ value: UInt32) -> Data { le16(UInt16(value & 0xFFFF)) + le16(UInt16(value >> 16)) }
}

extension String {
    var utf8Data: Data { Data(utf8) }
}
