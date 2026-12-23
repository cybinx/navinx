import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import Testing
@testable import PlaybackKit

/// The own engine's FLAC decoder and its seek finder (N87), against files the system's encoder wrote
/// and the system's own reading of them.
@Suite struct FLACDecodingTests {
    /// Every sample of `url` through the own decoder.
    private func decode(_ url: URL) async throws -> (info: FLACStreamInfo, samples: [Float]) {
        let song = FLACSong(bytes: SongBytes(url: url))
        let info = try await song.streamInfo()
        let reader = FLACReader(song: song, info: info)
        try await reader.seek(to: 0)
        var samples: [Float] = []
        var expected: Int64 = 0
        while let piece = try await reader.read() {
            #expect(piece.frame == expected)
            expected += Int64(piece.count)
            samples += piece.samples
        }
        return (info, samples)
    }

    @Test(arguments: [
        (1, 16, 44100.0), (2, 16, 44100.0), (2, 24, 96000.0), (1, 24, 48000.0),
        // N91: more than two channels.
        (3, 16, 44100.0), (6, 24, 48000.0), (8, 16, 44100.0),
    ])
    func itDecodesBitForBitAsTheSystemDoes(channels: Int, bits: Int, sampleRate: Double) async throws {
        let url = try TestAudio.tone(seconds: 3, sampleRate: sampleRate, channels: channels, bits: bits)
        let reference = try TestAudio.reference(url)
        let decoded = try await decode(url)
        #expect(decoded.info.channels == channels)
        #expect(decoded.info.bitsPerSample == bits)
        #expect(decoded.info.sampleRate == Int(sampleRate))
        #expect(decoded.info.totalSamples == Int64(reference.count / channels))
        #expect(decoded.samples.count == reference.count)
        #expect(decoded.samples == reference)
    }

    /// STREAMINFO holds the MD5 of the audio as the encoder saw it: the decoded samples, as little-endian
    /// integers of the file's width, must hash to it.
    @Test(arguments: [16, 24])
    func theDecodedAudioHashesToTheFilesOwnMD5(bits: Int) async throws {
        let url = try TestAudio.tone(seconds: 2, channels: 2, bits: bits)
        let decoded = try await decode(url)
        #expect(decoded.info.bitsPerSample == bits)
        let width = bits / 8
        let scale = Float(1 << (bits - 1))
        var raw = Data(capacity: decoded.samples.count * width)
        for sample in decoded.samples {
            let value = Int32(sample * scale)
            for byte in 0..<width { raw.append(UInt8(truncatingIfNeeded: value >> (8 * Int32(byte)))) }
        }
        let digest = Array(Insecure.MD5.hash(data: raw))
        // An encoder may leave the field empty (all zero); the system's writes it.
        #expect(decoded.info.md5 != [UInt8](repeating: 0, count: 16))
        #expect(digest == decoded.info.md5)
    }

    @Test func aSeekLandsOnTheExactSample() async throws {
        let url = try TestAudio.tone(seconds: 40, channels: 2)
        let reference = try TestAudio.reference(url)
        let song = FLACSong(bytes: SongBytes(url: url))
        let info = try await song.streamInfo()
        let reader = FLACReader(song: song, info: info)
        for target in [Int64(44100 * 33 + 17), 5, Int64(44100 * 12), info.totalSamples - 3, 0] {
            try await reader.seek(to: target)
            #expect(song.lastProbes <= FLACSong.probeLimit)
            let piece = try #require(try await reader.read())
            #expect(piece.frame == target)
            let from = Int(target) * 2
            #expect(Array(reference[from..<(from + piece.samples.count)]) == piece.samples)
        }
    }

    /// A stretch of zeros in the file (one library FLAC has one near its end): the finder gives up
    /// looking there, the reader plays silence for what's missing and the song still ends.
    @Test func aDamagedStretchNeitherLoopsNorShortensTheSong() async throws {
        let url = try TestAudio.tone(seconds: 40, channels: 2)
        let reference = try TestAudio.reference(url)
        var data = try Data(contentsOf: url)
        let hole = (data.count * 6 / 10)..<(data.count * 8 / 10)
        data.resetBytes(in: hole)
        let damaged = try TestAudio.directory().appending(path: "\(UUID().uuidString).flac")
        try data.write(to: damaged)

        let song = FLACSong(bytes: SongBytes(url: damaged))
        let info = try await song.streamInfo()
        let reader = FLACReader(song: song, info: info)
        // Into the hole: it lands on the exact sample all the same (silence there).
        let inside = info.totalSamples * 7 / 10
        try await reader.seek(to: inside)
        #expect(song.lastProbes <= FLACSong.probeLimit)
        var expected = inside
        var last: PCMPiece?
        while let piece = try await reader.read() {
            #expect(piece.frame == expected)
            expected += Int64(piece.count)
            last = piece
        }
        #expect(expected == info.totalSamples)
        // After the hole the audio is the file's again.
        let tail = try #require(last)
        let from = Int(tail.frame) * 2
        #expect(Array(reference[from..<(from + tail.samples.count)]) == tail.samples)
    }

    /// Zeros to the file's end: the song ends where the audio does, without looking forever.
    @Test func aFileCutToZerosEndsEarly() async throws {
        let url = try TestAudio.tone(seconds: 20)
        var data = try Data(contentsOf: url)
        data.resetBytes(in: (data.count / 2)..<data.count)
        let damaged = try TestAudio.directory().appending(path: "\(UUID().uuidString).flac")
        try data.write(to: damaged)
        let song = FLACSong(bytes: SongBytes(url: damaged))
        let info = try await song.streamInfo()
        let reader = FLACReader(song: song, info: info)
        try await reader.seek(to: 0)
        var frames: Int64 = 0
        while let piece = try await reader.read() { frames += Int64(piece.count) }
        #expect(frames > 0 && frames < info.totalSamples)
        try await reader.seek(to: info.totalSamples * 9 / 10)
        #expect(song.lastProbes <= FLACSong.probeLimit)
    }

    @Test func whatIsNotFLACIsNotForThisEngine() async throws {
        let url = try TestAudio.tone(seconds: 1, flac: false)
        let song = FLACSong(bytes: SongBytes(url: url))
        do {
            _ = try await song.streamInfo()
            Issue.record("a CAF file opened as FLAC")
        } catch {
            #expect(PlayTrouble(error).isUnplayable)
        }
    }

    /// N91: a song of more than two channels goes out in the layout the system's own reading gives it, and the
    /// renderer's buffers take that layout.
    @Test(arguments: [3, 4, 5, 6, 7, 8])
    func aSurroundSongKeepsTheSystemsLayout(channels: Int) async throws {
        let url = try TestAudio.tone(seconds: 0.5, sampleRate: 48000, channels: channels)
        let system = try AVAudioFile(forReading: url).processingFormat.channelLayout?.layoutTag
        let song = FLACSong(bytes: SongBytes(url: url))
        let format = try await song.open()
        #expect(format.channels == channels)
        #expect(format.channelLayout == system)
        let reader = try await song.makeReader()
        try await reader.seek(to: 0)
        let piece = try #require(try await reader.read())
        var maker = SampleBufferMaker()
        let made = maker.make(piece, format: format, at: .zero)
        let buffer = try #require(made)
        let described = CMAudioFormatDescriptionGetChannelLayout(try #require(buffer.formatDescription), sizeOut: nil)
        #expect(described?.pointee.mChannelLayoutTag == format.channelLayout)
    }

    /// N91: a 32-bit FLAC (the system's encoder writes 24 at most, so the file is made here): two channels as
    /// they are, then left and side, whose side channel needs 33 bits.
    @Test func aThirtyTwoBitSongDecodesExactly() async throws {
        let frames = 1024
        let left = (0..<frames).map { Int32(clamping: 2_000_000_000 - Int64($0) * 1_000_003) }
        let right = (0..<frames).map { Int32(clamping: -2_000_000_000 + Int64($0) * 999_983) }
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).flac")
        try ThirtyTwoBitFLAC.make(left: left, right: right).write(to: url)
        let decoded = try await decode(url)
        #expect(decoded.info.bitsPerSample == 32)
        #expect(decoded.info.channels == 2)
        let scale = 1 / Float(1 << 31)
        var expected: [Float] = []
        for _ in 0..<2 {
            for index in 0..<frames { expected += [Float(left[index]) * scale, Float(right[index]) * scale] }
        }
        #expect(decoded.samples.count == expected.count)
        #expect(decoded.samples == expected)
    }
}

/// A 32-bit stereo FLAC of two frames, made bit by bit (N91): the first frame's channels stored as they are, the
/// second's as left and side (side = left - right, 33 bits). Verbatim subframes; STREAMINFO without an MD5.
private enum ThirtyTwoBitFLAC {
    struct Bits {
        var bytes: [UInt8] = []
        private var current: UInt8 = 0
        private var used = 0

        mutating func put(_ value: UInt64, _ count: Int) {
            for shift in stride(from: count - 1, through: 0, by: -1) {
                current = (current << 1) | UInt8((value >> UInt64(shift)) & 1)
                used += 1
                if used == 8 {
                    bytes.append(current)
                    current = 0
                    used = 0
                }
            }
        }

        mutating func align() {
            if used > 0 { put(0, 8 - used) }
        }
    }

    static func make(left: [Int32], right: [Int32]) -> Data {
        let frames = left.count
        var file = Bits()
        file.bytes = Array("fLaC".utf8)
        file.put(0x80, 8)                       // the last metadata block, STREAMINFO
        file.put(34, 24)
        file.put(UInt64(frames), 16)            // min and max block
        file.put(UInt64(frames), 16)
        file.put(0, 24)                         // min and max frame size: unknown
        file.put(0, 24)
        file.put(48000, 20)
        file.put(1, 3)                          // 2 channels
        file.put(31, 5)                         // 32 bits
        file.put(UInt64(frames * 2), 36)
        file.put(0, 64)                         // no MD5
        file.put(0, 64)
        var bytes = file.bytes
        for (number, assignment) in [(0, 1), (1, 8)] {
            var frame = Bits()
            frame.put(0xFFF8, 16)               // sync, fixed block size
            frame.put(10, 4)                    // 1024 samples
            frame.put(10, 4)                    // 48 kHz
            frame.put(UInt64(assignment), 4)
            frame.put(7, 3)                     // 32 bits
            frame.put(0, 1)
            frame.put(UInt64(number), 8)        // the frame's number
            let header = frame.bytes
            frame.put(UInt64(header.withUnsafeBufferPointer { FrameChecks.crc8($0.baseAddress!, $0.count) }), 8)
            for channel in 0..<2 {
                frame.put(0b0000_0010, 8)       // verbatim, no wasted bits
                let isSide = assignment == 8 && channel == 1
                let width = isSide ? 33 : 32
                for index in 0..<frames {
                    let value: Int64 = channel == 0 ? Int64(left[index])
                        : isSide ? Int64(left[index]) - Int64(right[index]) : Int64(right[index])
                    frame.put(UInt64(bitPattern: value) & ((1 << UInt64(width)) - 1), width)
                }
            }
            frame.align()
            let body = frame.bytes
            frame.put(UInt64(body.withUnsafeBufferPointer { FrameChecks.crc16($0.baseAddress!, $0.count) }), 16)
            bytes += frame.bytes
        }
        return Data(bytes)
    }
}

/// `SongBytes` (N87): ranged fetching into a kept file, and C68's retry rules.
@Suite struct SongBytesTests {
    let queue = DispatchQueue(label: "test.song-bytes")
    let address = URL(string: "https://music.example/rest/stream?id=1")!

    private func blob(_ count: Int) -> Data {
        var seed: UInt32 = 7
        return Data((0..<count).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(truncatingIfNeeded: seed >> 24)
        })
    }

    private func makeBytes(_ connections: BlobConnections, window: TimeInterval = 5) -> SongBytes {
        SongBytes(
            url: address, connections: connections, retry: FeedRetry(waits: [0.01], window: window, timeout: 30), queue: queue
        )
    }

    @Test func bytesArriveOnceAndAreKept() async throws {
        let blob = blob(300_000)
        let connections = BlobConnections(queue: queue, blob: blob)
        let bytes = makeBytes(connections)
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(bytes.totalLength == Int64(blob.count))
        #expect(bytes.isHere(from: 0))
        #expect(Data(try await bytes.readFully(at: 123_456, count: 1000)) == blob.subdata(in: 123_456..<124_456))
        #expect(try await bytes.read(at: Int64(blob.count), count: 10).isEmpty)
        #expect(queue.sync { connections.starts } == [0])
        bytes.close()
    }

    @Test func aReadFarAheadAsksThere() async throws {
        let blob = blob(4 << 20)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.chunk = 16 * 1024
        connections.chunkDelay = 0.02
        let bytes = makeBytes(connections)
        _ = try await bytes.read(at: 0, count: 10)
        let far = 3 << 20
        #expect(Data(try await bytes.readFully(at: Int64(far), count: 5000)) == blob.subdata(in: far..<(far + 5000)))
        #expect(queue.sync { connections.starts } == [0, Int64(far)])
        #expect(!bytes.isHere(from: 0))
        bytes.close()
    }

    @Test func aDroppedConnectionIsAskedAgainAtTheMissingByte() async throws {
        let blob = blob(300_000)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.cuts = [100_000]
        let bytes = makeBytes(connections)
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(queue.sync { connections.starts } == [0, 100_000])
        // On a new session, not the one the connection dropped on.
        #expect(queue.sync { connections.renewals } == 1)
        bytes.close()
    }

    @Test func itGivesUpAfterTheWindowForTheNetworksSakeAndCanBeAskedAgain() async throws {
        let blob = blob(200_000)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.cuts = [50_000]
        connections.goesDownAfterCut = true
        let bytes = makeBytes(connections, window: 0.2)
        _ = try await bytes.readFully(at: 0, count: 50_000)
        do {
            _ = try await bytes.readFully(at: 50_000, count: 1000)
            Issue.record("read past a dead network")
        } catch {
            #expect(PlayTrouble(error).isNetwork)
        }
        // The network is back and the model loads the song again: what was fetched is still here.
        queue.sync { connections.isDown = false }
        bytes.revive()
        #expect(Data(try await bytes.readFully(at: 0, count: blob.count)) == blob)
        #expect(queue.sync { connections.starts.last } == 50_000)
        bytes.close()
    }

    @Test func aRefusalIsNotTheNetworks() async throws {
        let connections = BlobConnections(queue: queue, blob: blob(1000))
        connections.status = 404
        let bytes = makeBytes(connections)
        do {
            _ = try await bytes.read(at: 0, count: 10)
            Issue.record("read a 404")
        } catch {
            let trouble = PlayTrouble(error)
            #expect(!trouble.isNetwork && !trouble.isUnplayable)
        }
        #expect(queue.sync { connections.starts.count } == 1)
    }

    @Test func aGatewaysBadAnswerIsTriedAgain() async throws {
        let blob = blob(10_000)
        let connections = BlobConnections(queue: queue, blob: blob)
        connections.status = 502
        let bytes = makeBytes(connections)
        async let read = bytes.readFully(at: 0, count: blob.count)
        try await Task.sleep(for: .milliseconds(100))
        queue.sync { connections.status = nil }
        #expect(Data(try await read) == blob)
        #expect(queue.sync { connections.starts.count } >= 2)
        bytes.close()
    }

    @Test func aStreamWithNoLengthIsNotForThisEngine() async throws {
        let connections = BlobConnections(queue: queue, blob: blob(1000))
        connections.sendsWholeOnly = true
        let bytes = makeBytes(connections)
        do {
            _ = try await bytes.read(at: 0, count: 10)
            Issue.record("read a stream with no length")
        } catch {
            #expect(PlayTrouble(error).isUnplayable)
        }
    }

    @Test func aStreamedFLACDecodesAndSeeksAsItsFileDoes() async throws {
        let url = try TestAudio.tone(seconds: 30, channels: 2)
        let reference = try TestAudio.reference(url)
        let connections = BlobConnections(queue: queue, blob: try Data(contentsOf: url))
        connections.chunk = 8 * 1024
        connections.chunkDelay = 0.02
        let song = FLACSong(bytes: makeBytes(connections))
        let info = try await song.streamInfo()
        let reader = FLACReader(song: song, info: info)
        let target = Int64(44100 * 25)
        try await reader.seek(to: target)
        let piece = try #require(try await reader.read())
        #expect(piece.frame == target)
        #expect(Array(reference[(Int(target) * 2)..<(Int(target) * 2 + piece.samples.count)]) == piece.samples)
        // The seek asked where it guessed the place to be, not for everything before it.
        #expect(queue.sync { connections.starts.count } >= 2)
        #expect(!song.bytes.has(Int64(connections.blob.count / 2), count: 1))
        song.bytes.close()
    }
}
