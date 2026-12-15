import Foundation
import Testing
@testable import SubsonicKit

/// N88: telling the server's error from a song.
@Suite struct SongReplyTests {
    @Test func jsonXMLAndWebPagesAreNotAudio() {
        #expect(SongReply.isNotAudio(mimeType: "application/json"))
        #expect(SongReply.isNotAudio(mimeType: "application/json; charset=utf-8"))
        #expect(SongReply.isNotAudio(mimeType: "text/xml"))
        #expect(SongReply.isNotAudio(mimeType: "text/html"))
        #expect(!SongReply.isNotAudio(mimeType: "audio/flac"))
        #expect(!SongReply.isNotAudio(mimeType: "audio/mpeg"))
        #expect(!SongReply.isNotAudio(mimeType: "application/octet-stream"))
        #expect(!SongReply.isNotAudio(mimeType: nil))
    }

    @Test func aSubsonicErrorGivesItsMessage() {
        let json = Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70,"message":"File not found"}}}"#.utf8)
        #expect(SongReply.serverError(in: json) == "File not found")
        let xml = Data(#"<?xml version="1.0" encoding="UTF-8"?><subsonic-response status="failed" version="1.16.1"><error code="0" message="Cannot read file"/></subsonic-response>"#.utf8)
        #expect(SongReply.serverError(in: xml) == "Cannot read file")
        let bare = Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1"}}"#.utf8)
        #expect(SongReply.serverError(in: bare) == SongReply.standIn)
    }

    @Test func aSongOrAnAnswerThatWorkedIsNoError() {
        #expect(SongReply.serverError(in: Data([0x66, 0x4C, 0x61, 0x43, 0, 0, 0, 34])) == nil)
        #expect(SongReply.serverError(in: Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1"}}"#.utf8)) == nil)
        #expect(SongReply.serverError(in: Data()) == nil)
    }
}
