/// Flutter `PlayerUiSettingsService`'s switches that Navinx keeps (C22); in `AppCore` since M3, so the iPhone's
/// and the Mac's Settings read the one key.
public nonisolated enum PlayerDisplayOptions {
    /// "Show Star Ratings", off by default (Flutter's key).
    public static let showsRatingStars = "player_show_star_ratings"
}
