import Foundation

/// What Settings' lights say of one of the server's add-ons (N83, D310).
public enum ServerFeature: Sendable, Equatable {
    /// This server answers for it.
    case on
    /// It isn't set up here: the music server's own answer, or a refusal.
    case off
    /// Couldn't tell: no answer, a server error, or nothing to ask with yet.
    case unknown
}
