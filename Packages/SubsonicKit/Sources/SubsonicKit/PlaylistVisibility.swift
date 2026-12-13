import Foundation

/// Whose playlist it is (C114, D293). Since D297 the app lists every playlist the server gives (an admin
/// sees every user's again, as Navidrome lists them); the import still matches and writes only into the
/// user's own. A playlist that names no owner counts as the user's (a server that leaves the field out).
/// Usernames compare as the sign-in does: no spaces around them, any case (Navidrome's usernames don't
/// depend on case).
extension Playlist {
    /// Made by `username`, or naming no owner.
    public func isOwned(by username: String) -> Bool {
        guard let owner = Self.folded(owner), !owner.isEmpty else { return true }
        return owner == Self.folded(username)
    }

    private static func folded(_ name: String?) -> String? {
        name?.trimmingCharacters(in: .whitespaces).lowercased()
    }
}

extension Sequence<Playlist> {
    /// The playlists `username` made (`Playlist.isOwned`), in their order: what an import may match or
    /// write into, never another user's of the same name, public or not.
    public func owned(by username: String) -> [Playlist] {
        filter { $0.isOwned(by: username) }
    }
}
