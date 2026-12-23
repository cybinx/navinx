import Foundation

/// C105 (D284): when the song lined up next is handed to the player, which starts fetching it at once (both
/// engines; in its own file since N91). On mobile data the two downloads shared the bandwidth, so the current
/// song's data ran out sooner in an outage. A downloaded current song, or one fully fetched, lines the next one
/// up at once; else it waits until the current one is fetched, or this close to its end (so the change stays
/// gapless). N95: a crossfade's `overlap` (song seconds) earlier on the own engine, whose feed reaches the overlap's
/// start up to `lead` seconds ahead of the listener.
enum NextLineUp {
    static let lead: TimeInterval = 30

    static func isDue(
        currentIsFile: Bool, isFetched: Bool, position: TimeInterval?, duration: TimeInterval?, overlap: TimeInterval = 0
    ) -> Bool {
        if currentIsFile || isFetched { return true }
        guard let position, let duration, duration > 0 else { return false }
        return duration - position <= lead + max(overlap, 0)
    }
}
