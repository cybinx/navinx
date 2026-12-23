import Foundation
import Testing
@testable import PlaybackKit

/// C49: the server's answers to a ranged request are read strictly.
@Suite struct FeedSessionTests {
    @Test func aPartMustStartWhereItWasAskedAndGiveTheTotal() {
        #expect(FeedSession.total(contentRange: "bytes 0-1/5000", offset: 0) == 5000)
        #expect(FeedSession.total(contentRange: "bytes 1000-4999/5000", offset: 1000) == 5000)
        #expect(FeedSession.total(contentRange: " Bytes 10-20/21 ", offset: 10) == 21)
        // A part from somewhere else, or no total: an error, never "the whole song".
        #expect(FeedSession.total(contentRange: "bytes 0-999/5000", offset: 1000) == nil)
        #expect(FeedSession.total(contentRange: "bytes 1000-1999/*", offset: 1000) == nil)
        #expect(FeedSession.total(contentRange: "bytes 1000-1999", offset: 1000) == nil)
        #expect(FeedSession.total(contentRange: nil, offset: 0) == nil)
        #expect(FeedSession.total(contentRange: "", offset: 0) == nil)
        #expect(FeedSession.total(contentRange: "bytes */5000", offset: 0) == nil)
        #expect(FeedSession.total(contentRange: "bytes 5-4/5000", offset: 5) == nil)
        #expect(FeedSession.total(contentRange: "bytes 0-5000/5000", offset: 0) == nil)
        #expect(FeedSession.total(contentRange: "bytes -1-10/5000", offset: -1) == nil)
        #expect(FeedSession.total(contentRange: "items 0-1/5000", offset: 0) == nil)
    }
}
