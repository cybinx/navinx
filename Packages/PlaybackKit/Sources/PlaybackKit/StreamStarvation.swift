import Foundation

/// C105 (D284): a streamed song whose data ran out with no failure. When a stream's load gives up (an outage
/// longer than the feed's retry window), `AVPlayer` doesn't fail the item: it says it's playing, its clock
/// creeps on at well under the speed asked for, and the sound has stopped (on the phone, likely the next
/// song's, decoded for the gapless change, while the app still shows this one). Seen on the simulator: the
/// clock at 0.4–0.65× for minutes, `timeControlStatus` playing, the item ready, no error.
///
/// Only the decision lives here: `QueuePlayerEngine` feeds it the clock and calls the song failed for the
/// network's sake, so C68's reload brings it back where its sound stopped.
struct StreamStarvation {
    /// How long the clock must run slow before it counts (seconds of wall time).
    static let window: TimeInterval = 2.5
    /// Below this share of the speed asked for, the clock isn't the sound's.
    static let slowShare = 0.75
    /// Near the song's end the change to the next song is the player's own business.
    static let endMargin: TimeInterval = 2

    /// Where the slow run started: the wall time and the song's place.
    private(set) var slowSince: (wall: TimeInterval, position: TimeInterval)?
    private var last: (wall: TimeInterval, position: TimeInterval)?

    enum Verdict: Equatable {
        case fine
        /// The data ran out: the song stopped sounding at `position`.
        case starved(position: TimeInterval)
    }

    /// Anything that moves or stops the clock on purpose (a load, a seek, a pause, a speed change, a song
    /// change): the next ticks start afresh.
    mutating func reset() {
        slowSince = nil
        last = nil
    }

    /// One tick while the player says it's playing: `wall` a monotonic clock, `position` the song's place,
    /// `rate` the speed asked for, `duration` the song's length (nil while unknown).
    mutating func tick(wall: TimeInterval, position: TimeInterval, rate: Double, duration: TimeInterval?) -> Verdict {
        defer { last = (wall, position) }
        guard rate > 0, let duration, duration > 0, position < duration - Self.endMargin, let last else {
            slowSince = nil
            return .fine
        }
        let elapsed = wall - last.wall
        // A late tick, or the clock going back: not a measure.
        guard elapsed > 0, elapsed < 2 else {
            slowSince = nil
            return .fine
        }
        let moved = position - last.position
        guard moved >= 0, moved < elapsed * rate * Self.slowShare else {
            slowSince = nil
            return .fine
        }
        if slowSince == nil { slowSince = last }
        guard let since = slowSince, wall - since.wall >= Self.window else { return .fine }
        return .starved(position: since.position)
    }
}

/// C105 (D284): when the song lined up next is handed to the player, which starts fetching it at once. On
/// mobile data the two downloads shared the bandwidth, so the current song's data ran out sooner in an
/// outage. A downloaded current song, or one fully fetched, lines the next one up at once; else it waits
/// until the current one is fetched, or this close to its end (so the change stays gapless).
enum NextLineUp {
    static let lead: TimeInterval = 30

    static func isDue(currentIsFile: Bool, isFetched: Bool, position: TimeInterval?, duration: TimeInterval?) -> Bool {
        if currentIsFile || isFetched { return true }
        guard let position, let duration, duration > 0 else { return false }
        return duration - position <= lead
    }
}
