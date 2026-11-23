import Foundation
import Testing
@testable import ImportKit

@Suite struct ZipArchiveTests {
    private let text = String(repeating: "Paper Lanterns by The Quiet Fields. ", count: 200).utf8Data

    @Test func readsStoredAndDeflatedEntries() throws {
        let zip = TestZip.make([
            TestZip.File(path: "Spotify Account Data/", data: Data()),
            TestZip.File(path: "Spotify Account Data/stored.txt", data: "hello".utf8Data),
            TestZip.File(path: "Spotify Account Data/deflated.txt", data: text, deflated: true),
            TestZip.File(path: "Spotify Account Data/empty.txt", data: Data(), deflated: false),
        ], comment: "a made-up archive")
        let archive = try ZipArchive(data: zip)
        #expect(archive.entries.map(\.fileName) == ["Spotify Account Data", "stored.txt", "deflated.txt", "empty.txt"])
        #expect(archive.entries[0].isDirectory)
        #expect(archive.entries[2].method == 8)
        #expect(archive.entries[2].compressedSize < text.count)

        let read = try archive.read { _ in true }
        #expect(read.map(\.entry.fileName) == ["stored.txt", "deflated.txt", "empty.txt"])
        #expect(read[0].data == "hello".utf8Data)
        #expect(read[1].data == text)
        #expect(read[2].data.isEmpty)
        #expect(try archive.read { $0.fileName == "stored.txt" }.count == 1)
    }

    @Test func refusesATruncatedFile() {
        let zip = TestZip.make([TestZip.File(path: "a.json", data: text, deflated: true)])
        #expect(throws: ZipArchive.Failure.damaged) { try ZipArchive(data: zip.prefix(zip.count - 10)) }
        #expect(throws: ZipArchive.Failure.damaged) { try ZipArchive(data: zip.prefix(40)) }
        #expect(throws: ZipArchive.Failure.damaged) { try ZipArchive(data: "not a zip".utf8Data) }
        #expect(throws: ZipArchive.Failure.damaged) { try ZipArchive(data: Data()) }
    }

    @Test func refusesDamagedContents() throws {
        var zip = TestZip.make([TestZip.File(path: "a.txt", data: "hello world".utf8Data)])
        // Flip a byte of the stored contents (after the 30-byte header and the 5-byte name).
        zip[37] ^= 0xFF
        let archive = try ZipArchive(data: zip)
        #expect(throws: ZipArchive.Failure.damaged) { try archive.read { _ in true } }
    }

    @Test func refusesWhatIsTooLarge() throws {
        let zip = TestZip.make([
            TestZip.File(path: "big.json", data: text, deflated: true),
            TestZip.File(path: "small.json", data: "{}".utf8Data),
        ])
        let tight = ZipArchive.Limits(archiveBytes: 1 << 20, entryCount: 10, entryBytes: 1_000, totalBytes: 10_000)
        let archive = try ZipArchive(data: zip, limits: tight)
        // The oversized entry is refused before anything is unpacked; the small one still reads.
        #expect(throws: ZipArchive.Failure.tooLarge) { try archive.contents(of: archive.entries[0]) }
        #expect(try archive.contents(of: archive.entries[1]) == "{}".utf8Data)

        let fewEntries = ZipArchive.Limits(archiveBytes: 1 << 20, entryCount: 1, entryBytes: 1 << 20, totalBytes: 1 << 20)
        #expect(throws: ZipArchive.Failure.tooLarge) { try ZipArchive(data: zip, limits: fewEntries) }

        let smallTotal = ZipArchive.Limits(archiveBytes: 1 << 20, entryCount: 10, entryBytes: 1 << 20, totalBytes: 100)
        #expect(throws: ZipArchive.Failure.tooLarge) { try ZipArchive(data: zip, limits: smallTotal).read { _ in true } }

        let smallArchive = ZipArchive.Limits(archiveBytes: 10, entryCount: 10, entryBytes: 1 << 20, totalBytes: 1 << 20)
        #expect(throws: ZipArchive.Failure.tooLarge) { try ZipArchive(data: zip, limits: smallArchive) }
    }

    @Test func refusesALyingSizeAndEncryption() throws {
        // The directory claims a larger unpacked size than the stream gives.
        var zip = TestZip.make([TestZip.File(path: "a.txt", data: text, deflated: true)])
        let directory = try #require(zip.lastRange(of: Data([0x50, 0x4B, 0x01, 0x02]))).lowerBound
        zip[directory + 24] &+= 1
        #expect(throws: ZipArchive.Failure.damaged) { try ZipArchive(data: zip).read { _ in true } }

        var locked = TestZip.make([TestZip.File(path: "a.txt", data: "secret".utf8Data)])
        let lockedDirectory = try #require(locked.lastRange(of: Data([0x50, 0x4B, 0x01, 0x02]))).lowerBound
        locked[lockedDirectory + 8] |= 0x01
        #expect(throws: ZipArchive.Failure.unsupported) { try ZipArchive(data: locked).read { _ in true } }
    }

    @Test func checksumsMatchTheStandard() {
        #expect(CRC32.checksum("123456789".utf8Data) == 0xCBF4_3926)
        #expect(CRC32.checksum(Data()) == 0)
    }
}
