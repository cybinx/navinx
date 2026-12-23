import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// N124: files damaged, cut or oddly written. None may crash, hang or loop, and what's good in them plays.
@Suite struct DamagedFileTests {
    static func file(_ bytes: [UInt8], _ suffix: String) throws -> URL {
        let url = try TestAudio.directory().appending(path: "\(UUID().uuidString).\(suffix)")
        try Data(bytes).write(to: url)
        return url
    }

    static func number(_ value: UInt64, _ width: Int) -> [UInt8] {
        (0..<width).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * (width - 1 - $0))) }
    }

    static func box(_ type: String, _ body: [UInt8]) -> [UInt8] {
        number(UInt64(8 + body.count), 4) + Array(type.utf8) + body
    }

    /// A box with a 64-bit size of its own choosing, and no body.
    static func longBox(_ type: String, size: UInt64) -> [UInt8] {
        number(1, 4) + Array(type.utf8) + number(size, 8)
    }

    static func place(of word: String, in bytes: [UInt8]) throws -> Int {
        try #require(Data(bytes).firstRange(of: Data(word.utf8))).lowerBound
    }

    /// Opened as the engine does, by its bytes.
    static func song(_ url: URL, listed: TimeInterval? = nil) -> PickedSong {
        PickedSong(bytes: SongBytes(url: url), named: AudioContainer.named(suffix: url.pathExtension, contentType: nil), listedDuration: listed)
    }

    static func samples(_ song: any SongDecoder, from frame: Int64 = 0) async throws -> [Float] {
        _ = try await song.open()
        let reader = try await song.makeReader()
        try await reader.seek(to: frame)
        var out: [Float] = []
        var expected = frame
        while let piece = try await reader.read() {
            #expect(piece.frame == expected)
            expected += Int64(piece.count)
            out += piece.samples
        }
        return out
    }

    /// The song isn't for this engine, and says so instead of crashing or hanging.
    static func expectRefused(_ url: URL, because reason: String? = nil, _ location: SourceLocation = #_sourceLocation) async {
        do {
            _ = try await song(url).open()
            Issue.record("it opened", sourceLocation: location)
        } catch {
            let trouble = PlayTrouble(error)
            #expect(trouble.isUnplayable, sourceLocation: location)
            if let reason { #expect(trouble.message.contains(reason), "\(trouble.message)", sourceLocation: location) }
        }
    }

    // MARK: MPEG-4 boxes

    @Test func anMP4BoxLargerThanAnyFileIsRefused() async throws {
        let front = Array(try Data(contentsOf: try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 0.5)))
        let type = Int(front[0..<4].reduce(0) { ($0 << 8) | Int($1) })
        // Before the description, and the description itself.
        await Self.expectRefused(try Self.file(front[..<type] + Self.longBox("free", size: 0x7FFF_FFFF_FFFF_FFF0) + front[type...], "m4a"))
        let moov = try Self.place(of: "moov", in: front) - 4
        await Self.expectRefused(try Self.file(front[..<moov] + Self.longBox("moov", size: .max >> 1) + front[(moov + 8)...], "m4a"))
        // Inside a description at the file's end.
        let (url, offset) = try ToolboxDecodingTests.moovLast(try Self.file(front, "m4a"))
        let last = Array(try Data(contentsOf: url))
        let body = Array(last[(Int(offset) + 8)...])
        var nested: [UInt8] = []
        for _ in 0..<20_000 { nested = Self.number(UInt64(8 + nested.count), 4) + Array("trak".utf8) + nested }
        for child in [
            Self.longBox("udta", size: 0xFFFF_FFFF_FFFF_FFF0), Self.longBox("udta", size: .max >> 1), nested,
            Self.box("co64", Self.number(1, 8) + Self.number(.max >> 1, 8)),
        ] {
            await Self.expectRefused(try Self.file(last[..<Int(offset)] + Self.box("moov", body + child), "m4a"))
        }
    }

    /// Four billion samples of one size keep Apple's parser busy for ever: such a table never reaches it.
    @Test(.timeLimit(.minutes(1))) func aSampleTableNoFileCanHoldIsRefused() async throws {
        let good = Array(try Data(contentsOf: try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 0.5)))
        let sizes = try Self.place(of: "stsz", in: good)
        for (size, count) in [(UInt64.max, UInt64.max), (1, .max), (0, .max)] {
            var bytes = good
            bytes.replaceSubrange((sizes + 8)..<(sizes + 16), with: Self.number(size, 4) + Self.number(count, 4))
            await Self.expectRefused(try Self.file(bytes, "m4a"), because: "table")
        }
        for (table, at) in [("stco", 8), ("stsc", 8), ("stts", 8)] {
            var bytes = good
            let place = try Self.place(of: table, in: bytes) + at
            bytes.replaceSubrange(place..<(place + 4), with: Self.number(.max, 4))
            await Self.expectRefused(try Self.file(bytes, "m4a"), because: "table")
        }
    }

    /// The same in a downloaded fragmented file: a run of samples with no sizes of their own.
    @Test(.timeLimit(.minutes(1))) func aFragmentsRunNoFileCanHoldIsRefused() async throws {
        var bytes = Array(try Data(contentsOf: try ToolboxDecodingTests.fixture("fragmented-sweep.m4a")))
        let run = try Self.place(of: "trun", in: bytes)
        bytes.replaceSubrange((run + 4)..<(run + 12), with: Self.number(1, 4) + Self.number(.max, 4))
        await Self.expectRefused(try Self.file(bytes, "m4a"), because: "table")
    }

    /// A run that says its bytes lie past the file's end gives packets without any: the song ends there, instead of
    /// waiting on them for ever.
    @Test(.timeLimit(.minutes(1))) func aFragmentPointingPastTheFileEndsTheSong() async throws {
        var bytes = Array(try Data(contentsOf: try ToolboxDecodingTests.fixture("fragmented-sweep.m4a")))
        let runs = Data(bytes).ranges(of: Data("trun".utf8))
        let run = try #require(runs.last).lowerBound
        #expect(bytes[run + 7] & 1 == 1)
        bytes[run + 12] = 0x10
        let whole = try await Self.samples(Self.song(try ToolboxDecodingTests.fixture("fragmented-sweep.m4a")))
        let played = try await Self.samples(Self.song(try Self.file(bytes, "m4a")))
        #expect(!played.isEmpty && played.count < whole.count)
        #expect(played[...] == whole.prefix(played.count))
    }

    // MARK: Rates

    @Test func aRateNoSoundHasIsRefused() async throws {
        func caf(_ rate: Double) -> [UInt8] {
            Array("caff".utf8) + [0, 1, 0, 0] + Array("desc".utf8) + Self.number(32, 8) + Self.number(rate.bitPattern, 8)
                + Array("lpcm".utf8) + [0, 4, 1, 2, 16].flatMap { Self.number($0, 4) }
                + Array("data".utf8) + Self.number(4004, 8) + [UInt8](repeating: 0, count: 4004)
        }
        for rate in [Double.nan, .infinity, 1e300, -44100, 1] { await Self.expectRefused(try Self.file(caf(rate), "caf")) }
        #expect(try await Self.song(try Self.file(caf(44100), "caf")).open().sampleRate == 44100)
        // AIFF's 80-bit rate: infinite, and the largest there is.
        for rate in [[0x7F, 0xFF, 0x80] + [UInt8](repeating: 0, count: 7), [0x7F, 0xFE] + [UInt8](repeating: 0xFF, count: 8)] {
            let common = Self.box("COMM", Self.number(2, 2) + Self.number(1000, 4) + Self.number(16, 2) + rate)
            // AIFF chunks give their body's length alone.
            var chunk = Array("COMM".utf8) + Self.number(18, 4) + common[8...]
            chunk += Array("SSND".utf8) + Self.number(4008, 4) + [UInt8](repeating: 0, count: 4008)
            await Self.expectRefused(try Self.file(Array("FORM".utf8) + Self.number(UInt64(4 + chunk.count), 4) + Array("AIFF".utf8) + chunk, "aiff"))
        }
    }

    // MARK: Heads fetched ahead

    @Test func aHeadsDamagedHeadersNeverPointPastTheFile() {
        func rest(_ bytes: [UInt8], _ container: AudioContainer) -> HeadLayout.Found {
            let plan = HeadPlan(first: Int64(bytes.count), audio: 1000, container: container)
            _ = HeadSize.rest(of: plan, start: Data(bytes), total: 50_000)
            return HeadLayout.read(Data(bytes), total: 50_000, container: container)
        }
        let type = Self.box("ftyp", [UInt8](repeating: 0, count: 8))
        #expect(rest(type + Self.longBox("free", size: 0x7FFF_FFFF_FFFF_FFF0) + [UInt8](repeating: 0, count: 32), .mp4) == .init())
        #expect(rest(type + Self.longBox("mdat", size: .max >> 1) + [UInt8](repeating: 0, count: 32), .mp4) == .init())
        #expect(rest(type + Self.longBox("moov", size: .max >> 1) + [UInt8](repeating: 0, count: 32), .mp4) == .init())
        let caf = Array("caff".utf8) + [0, 1, 0, 0] + Array("free".utf8) + Self.number(.max >> 1, 8) + [UInt8](repeating: 0, count: 64)
        #expect(rest(caf, .caf).audioStart == nil)
        // An ID3 tag that says it's 256 MB, in a file of 50 KB.
        #expect(rest(Array("ID3".utf8) + [4, 0, 0, 0x7F, 0x7F, 0x7F, 0x7F] + [UInt8](repeating: 0, count: 64), .mp3).audioStart == nil)
    }

    // MARK: MP3

    /// A file cut out of a stream starts inside a frame, whose sound can hold what looks like another frame's header:
    /// Apple's parser settles on that one and finds nothing. It plays from the first whole frame.
    @Test(arguments: [100, 300], [false, true]) func anMP3StartingInsideAFramePlays(rest: Int, isTagged: Bool) async throws {
        let bare = Array(try Data(contentsOf: try ToolboxDecodingTests.bareMP3()))
        let frames = bare[Int(AudioContainer.tagLength(bare))...]
        let tag: [UInt8] = isTagged ? Array("ID3".utf8) + [4, 0, 0, 0, 0, 7, 0x68] + [UInt8](repeating: 0, count: 1000) : []
        let cut = [UInt8](repeating: 0x11, count: rest) + [0xFF, 0xF3, 0x12, 0xE9] + [UInt8](repeating: 0x11, count: 64)
        let whole = try await Self.samples(Self.song(try Self.file(Array(frames), "mp3")))
        let played = try await Self.samples(Self.song(try Self.file(tag + cut + frames, "mp3")))
        #expect(whole.count == 120 * 1152 * 2)
        #expect(played == whole)
    }

    /// Without a Xing header the length is a guess from the first frame: the listing's is shown when they're far apart.
    @Test func theListedLengthIsShownWhereTheFileSaysNone() async throws {
        let bare = try ToolboxDecodingTests.bareMP3()
        let guess = try await Self.song(bare).open().duration
        #expect(try await Self.song(bare, listed: 60).open().duration == 60)
        #expect(try await Self.song(bare, listed: guess.rounded(.down)).open().duration == guess)
        #expect(try await Self.song(bare, listed: 0).open().duration == guess)
        // Its sound isn't cut or lengthened by it.
        #expect(try await Self.samples(Self.song(bare, listed: 1)).count == 120 * 1152 * 2)
        let exact = try await Self.song(try ToolboxDecodingTests.mp3).open()
        #expect(try await Self.song(try ToolboxDecodingTests.mp3, listed: 60).open() == exact)
    }

    @MainActor @Test func thePlayerHandsOverTheListedLength() throws {
        let rig = try Rig()
        rig.player.playSong(PlaybackKitTests.song("a", duration: 200))
        #expect(rig.engine.loadedSources.last?.listedDuration == 200)
    }

    // MARK: M4A

    @Test func anM4AWithZerosAtItsEndPlaysToItsEnd() async throws {
        let good = try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC)
        let bytes = Array(try Data(contentsOf: good))
        let whole = try await Self.samples(Self.song(good))
        for zeros in [512, 70_000] {
            #expect(try await Self.samples(Self.song(try Self.file(bytes + [UInt8](repeating: 0, count: zeros), "m4a"))) == whole)
        }
    }

    /// The decoder refuses packets of zeros: silence in their place, and the rest where it belongs.
    @Test func anM4AWithZerosInsidePlaysOnAfterThem() async throws {
        let good = try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 6)
        var bytes = Array(try Data(contentsOf: good))
        let whole = try await Self.samples(Self.song(good))
        let hole = bytes.count / 2
        bytes.replaceSubrange(hole..<(hole + 1500), with: [UInt8](repeating: 0, count: 1500))
        let played = try await Self.samples(Self.song(try Self.file(bytes, "m4a")))
        #expect(played.count == whole.count)
        let quarter = whole.count / 4
        #expect(played.prefix(quarter) == whole.prefix(quarter))
        #expect(ToolboxDecodingTests.largestDifference(played.suffix(quarter), whole.suffix(quarter)) < 1e-5)
        #expect(played != whole)
    }

    // MARK: FLAC

    /// STREAMINFO's smallest block should leave the short last one out; some encoders count it.
    @Test func aFLACCountingItsShortLastBlockPlaysWhole() async throws {
        let good = try TestAudio.tone(seconds: 5, channels: 2)
        var bytes = Array(try Data(contentsOf: good))
        let whole = try TestAudio.reference(good)
        bytes.replaceSubrange(8..<10, with: [0, 100])
        let url = try Self.file(bytes, "flac")
        #expect(try await Self.samples(Self.song(url)) == whole)
        #expect(try await Self.samples(Self.song(url), from: 150_000) == Array(whole[300_000...]))
    }

    // MARK: No sound at all

    @Test func aSongWithNothingReadableFailsInsteadOfEnding() async throws {
        let info = try await FLACSong(bytes: SongBytes(url: try TestAudio.tone(seconds: 2))).streamInfo()
        var flac = Array(try Data(contentsOf: try TestAudio.tone(seconds: 2)))
        flac.replaceSubrange(Int(info.audioOffset)..<flac.count, with: [UInt8](repeating: 0, count: flac.count - Int(info.audioOffset)))
        var m4a = Array(try Data(contentsOf: try ToolboxDecodingTests.encoded(kAudioFormatMPEG4AAC, seconds: 1)))
        let audio = try Self.place(of: "mdat", in: m4a) + 4
        m4a.replaceSubrange(audio..<m4a.count, with: [UInt8](repeating: 0, count: m4a.count - audio))
        for (bytes, suffix) in [(flac, "flac"), (m4a, "m4a")] {
            let song = Self.song(try Self.file(bytes, suffix))
            do {
                _ = try await Self.samples(song)
                Issue.record("\(suffix) ended")
            } catch {
                #expect(PlayTrouble(error).isUnplayable)
            }
        }
        // A place with nothing after it, in a song that has sound, is still an end.
        let cut = Array(try Data(contentsOf: try TestAudio.tone(seconds: 20)))
        let song = Self.song(try Self.file(Array(cut.prefix(cut.count / 2)), "flac"))
        #expect(try await Self.samples(song, from: 19 * 44100).isEmpty)
        #expect(try await !Self.samples(song).isEmpty)
    }
}
