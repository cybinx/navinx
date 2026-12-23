import Foundation

/// The Mac's level bars (M12, D345): how a song's three bands (bass, middle, treble; `SongLevels`) become a row of
/// columns, and how a column moves from one level to the next. Pure, so it can be checked in a test; the drawing
/// is Core Animation's (`LevelPacer` in the Mac app).
public nonisolated enum LevelColumns {
    /// How long a column takes to rise to a louder level, and to fall to a quieter one (the time to cover about
    /// two thirds of the way): a quick rise and a slower fall, over the server's own meter smoothing, so nothing
    /// jitters.
    public static let rise: TimeInterval = 0.05
    public static let fall: TimeInterval = 0.16

    /// Column `index` of `count`, 0…1: the first is the bass, the last the treble, the bands eased into one another
    /// across the columns between.
    public static func level(_ bands: SIMD3<Float>, column index: Int, of count: Int) -> Float {
        guard count > 1 else { return bands.x }
        let place = Float(min(max(index, 0), count - 1)) / Float(count - 1) * 2
        let lower = min(Int(place), 1)
        let along = place - Float(lower)
        let eased = along * along * (3 - 2 * along)
        return bands[lower] * (1 - eased) + bands[lower + 1] * eased
    }

    /// A column `seconds` later on its way from `shown` toward `target`: never past it.
    public static func eased(from shown: Float, toward target: Float, after seconds: TimeInterval) -> Float {
        let time = target > shown ? rise : fall
        return shown + (target - shown) * Float(1 - exp(-max(seconds, 0) / time))
    }
}
