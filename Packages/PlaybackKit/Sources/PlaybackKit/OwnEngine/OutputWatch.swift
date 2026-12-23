import Foundation

/// N103 (D388): watches the own engine's sound output while it means to play, for the ways it can go silent with
/// nothing said. A sample-buffer renderer doesn't tell of these:
///
/// - **The system stopped the clock.** Apple's header: at an interruption (a call, Siri, another app's audio) the
///   synchronizer's rate is set to 0 by the system. The engine never did that itself while playing.
/// - **The clock stands still with its rate running:** the renderer renders nothing (its session taken away under
///   it, say), so the song would sit at one place "playing" for ever.
/// - **The feed has ended with the song unfinished** (a flush of the system's took for the engine's own, or any
///   other way): nothing more comes, and the clock holds where the samples ran out.
///
/// The engine looks every tick (`SampleEngine.tick`); each verdict holds for a while first, so a moment between two
/// steps of the engine's own (a run handing over to the next, the clock about to start) never counts.
struct OutputWatch {
    enum Verdict: Equatable {
        case fine
        case stoppedBySystem
        case clockStandsStill
        case feedEnded
    }

    /// What the engine sees at one tick.
    struct Glance {
        /// Wall seconds, from any start.
        var wall: TimeInterval
        /// Where the synchronizer's clock is, in timeline seconds.
        var clock: TimeInterval
        /// The synchronizer's rate.
        var rate: Float
        /// The engine means to play and has enough enqueued for the clock to run (not paused, not opening a song).
        var plays: Bool
        /// The engine holds the clock itself, waiting for samples.
        var isHeld: Bool
        /// The engine last set the clock running (and hasn't held it since).
        var isMeantToRun: Bool
        /// A run of the feed is under way.
        var isFeeding: Bool
        /// The last song's end is in: nothing more is to come.
        var isFinished: Bool
    }

    /// The rate at 0 this long: the system stopped it (the engine's own steps set it again within a turn).
    static let stoppedAfter: TimeInterval = 0.3
    /// The clock standing still this long under a running rate. Long, because AirPlay 2 may hold the clock while it
    /// fills its buffer at a start.
    static let stillAfter: TimeInterval = 5
    /// No run of the feed this long with the song unfinished (a run waits for the one before it for a moment).
    static let endedAfter: TimeInterval = 2

    private var stoppedSince: TimeInterval?
    private var stillSince: TimeInterval?
    private var lastClock: TimeInterval?
    private var endedSince: TimeInterval?

    /// Starts over (a new run of the feed, a new output, a pause).
    mutating func reset() {
        stoppedSince = nil
        stillSince = nil
        lastClock = nil
        endedSince = nil
    }

    mutating func look(_ glance: Glance) -> Verdict {
        guard glance.plays else {
            reset()
            return .fine
        }
        if !glance.isFeeding, !glance.isFinished {
            let since = endedSince ?? glance.wall
            endedSince = since
            if glance.wall - since >= Self.endedAfter {
                reset()
                return .feedEnded
            }
        } else {
            endedSince = nil
        }
        guard !glance.isHeld, glance.isMeantToRun else {
            // The engine's own hold, or the clock not started yet: it's meant to stand.
            stoppedSince = nil
            stillSince = nil
            lastClock = nil
            return .fine
        }
        if glance.rate == 0 {
            stillSince = nil
            lastClock = nil
            let since = stoppedSince ?? glance.wall
            stoppedSince = since
            if glance.wall - since >= Self.stoppedAfter {
                reset()
                return .stoppedBySystem
            }
            return .fine
        }
        stoppedSince = nil
        defer { lastClock = glance.clock }
        guard let last = lastClock, abs(glance.clock - last) < 0.000_5 else {
            stillSince = nil
            return .fine
        }
        let since = stillSince ?? glance.wall
        stillSince = since
        if glance.wall - since >= Self.stillAfter {
            reset()
            return .clockStandsStill
        }
        return .fine
    }
}
