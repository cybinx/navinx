/// Spotlight's index (`SpotlightIndex`) stays in each app beside its App Intents entities and shortcuts, whose
/// metadata is the app target's own; the shared models reach it through these, set once at launch (M2).
/// Until then (tests, the Mac before M7) they do nothing.
public enum SpotlightHooks {
    /// `SpotlightIndex.refresh(profileID:account:)`: the saved library `profileID`, as `account`'s.
    public static var refresh: (_ profileID: String, _ account: String) -> Void = { _, _ in }
    /// `SpotlightIndex.serverChanged()`: signed out, Disconnect, or another server.
    public static var serverChanged: () -> Void = {}
}
