import Foundation
import Testing
@testable import AppCore

/// Now playing's times, the scrubber's drag and the backdrop's brightness (moved from the iPhone's tests with
/// the types in M5).
struct NowPlayingTimesTests {
    // MARK: Times

    @Test func timesHaveTwoDigitMinutesUntilAnHour() {
        #expect(PlayerTime.format(0) == "00:00")
        #expect(PlayerTime.format(65.9) == "01:05")
        #expect(PlayerTime.format(3599) == "59:59")
        #expect(PlayerTime.format(3723) == "1:02:03")
    }

    @Test func oddTimesShowAsZero() {
        #expect(PlayerTime.format(-4) == "00:00")
        #expect(PlayerTime.format(.nan) == "00:00")
        #expect(PlayerTime.format(.infinity) == "00:00")
    }

    @Test func remainingTimeNeverGoesPastZero() {
        #expect(PlayerTime.remaining(position: 30, duration: 90) == "-01:00")
        #expect(PlayerTime.remaining(position: 95, duration: 90) == "-00:00")
    }

    // MARK: The scrubber's drag

    @Test func aDragShowsTheFingerAndSeeksWhereItLifts() {
        var drag = ScrubDrag()
        drag.move(to: 40, song: "a")
        #expect(drag.position == 40)
        #expect(drag.end(at: 55, song: "a") == 55)
        #expect(drag == ScrubDrag())
    }

    @Test func aDragHeldIntoTheNextSongSeeksNothing() {
        var drag = ScrubDrag()
        drag.move(to: 40, song: "a")
        drag.songChanged()
        drag.move(to: 50, song: "b")
        #expect(drag.position == nil)
        #expect(drag.end(at: 50, song: "b") == nil)
    }

    /// Re-check item 3 (2026-11-15): a touch the page's swipe took over left the bar and times frozen,
    /// and the next song's first drag neither followed nor sought.
    @Test func aCancelledDragLetsGoWithoutSeekingAndTheNextDragWorks() {
        var drag = ScrubDrag()
        drag.move(to: 40, song: "a")
        drag.cancel()
        #expect(drag.position == nil && !drag.isDragging)
        drag.move(to: 70, song: "b")
        #expect(drag.position == 70)
        #expect(drag.end(at: 75, song: "b") == 75)
    }

    // MARK: Backdrop brightness

    private func pixels(_ colors: [(count: Int, red: UInt8, green: UInt8, blue: UInt8)]) -> [UInt8] {
        colors.flatMap { color in
            Array(repeating: [color.red, color.green, color.blue, 255], count: color.count).flatMap { $0 }
        }
    }

    @Test func aBlackCoverIsDarkAndAWhiteCoverBright() throws {
        let black = try #require(CoverLuminance.estimate(rgba: pixels([(100, 0, 0, 0)])))
        let white = try #require(CoverLuminance.estimate(rgba: pixels([(100, 255, 255, 255)])))
        #expect(black < 0.001)
        #expect(white > 0.99)
    }

    @Test func noPixelsGiveNoEstimate() {
        #expect(CoverLuminance.estimate(rgba: []) == nil)
    }

    @Test func aSmallBrightAreaStillPullsTheEstimateUp() throws {
        // A sun: 5 % white on black, so 0.4 of the brightest colour counts.
        let sun = try #require(CoverLuminance.estimate(rgba: pixels([(95, 0, 0, 0), (5, 255, 255, 255)])))
        #expect(abs(sun - 0.4) < 0.01)
    }

    @Test func specksTooSmallToBeAColourDontCount() throws {
        let specks = try #require(CoverLuminance.estimate(rgba: pixels([(199, 0, 0, 0), (1, 255, 255, 255)])))
        #expect(specks < 0.001)
    }

    @Test func theScrimFollowsFlutterAndStaysInRange() {
        let dark = CoverLuminance.scrim(brightness: 0)
        #expect(dark.top == 0.30)
        #expect(dark.middle == 0.22)
        #expect(dark.bottom == 0.58)
        let bright = CoverLuminance.scrim(brightness: 5)
        #expect(abs(bright.top - 0.55) < 0.0001)
        #expect(abs(bright.middle - 0.58) < 0.0001)
        #expect(abs(bright.bottom - 0.82) < 0.0001)
    }
}
