import Foundation
import SharedKit
import SubsonicKit

// MARK: The saved library

/// The lists of the saved library (`LibraryCache`) of the server signed in, read without a
/// `LibraryModel`, so they answer with no window and offline. The songs aren't kept here.
@MainActor
public final class SavedLibrary {
    public static let shared = SavedLibrary()

    public nonisolated struct Lists: Sendable {
        public var albums: [Album]
        public var latestAlbums: [Album]
        public var artists: [Artist]
        public var playlists: [Playlist]
    }

    /// Whose library is read: the profile (the saved copy's name) and, once signed in, which account
    /// it is (`AccountKey.mark`), so a copy another account left under the same profile isn't used.
    public nonisolated struct Owner: Equatable, Sendable {
        public var profileID: String
        public var account: String?
    }

    private var kept: (owner: Owner, lists: Lists)?
    /// The one signed in, or the one saved as signed in (before the sign-in, with no account to check).
    public var owner: @MainActor () -> Owner? = {
        guard let account = IntentServices.shared?.account, let id = account.storedProfileID else { return nil }
        return Owner(profileID: id.uuidString, account: account.active?.accountKey.mark)
    }

    public func lists() async -> Lists? {
        guard let owner = owner() else { return nil }
        if let kept, kept.owner == owner { return kept.lists }
        guard let snapshot = await LibraryCache.standard.load(key: owner.profileID, account: owner.account) else { return nil }
        let lists = Self.lists(from: snapshot)
        kept = (owner, lists)
        return lists
    }

    /// Every song of the saved library, read afresh (Shuffle Library).
    public func allSongs() async -> [Song] {
        guard let owner = owner() else { return [] }
        return await LibraryCache.standard.load(key: owner.profileID, account: owner.account)?.allSongs ?? []
    }

    /// After a sync's save or a sign-out.
    public func forget() {
        kept = nil
    }

    public nonisolated static func lists(from snapshot: LibrarySnapshot) -> Lists {
        Lists(
            albums: LibraryMatching.unique(snapshot.allAlbums + snapshot.latestAlbums),
            latestAlbums: snapshot.latestAlbums,
            artists: snapshot.artists,
            playlists: snapshot.playlists
        )
    }
}

/// Finding a spoken or typed name among the library's (pure, for the tests).
public nonisolated enum LibraryMatching: Sendable {
    /// The items whose name holds `text` (case and accents ignored): the same name first, then names
    /// starting with it, then the rest; at most `limit`. `keepsUnmatched`: the server's search found them,
    /// so those it found by other words come last rather than going.
    public static func rank<Item>(
        _ items: [Item],
        name: (Item) -> String,
        matching text: String,
        limit: Int = 50,
        keepsUnmatched: Bool = false
    ) -> [Item] {
        let wanted = fold(text)
        guard !wanted.isEmpty else { return [] }
        var ranked: [(rank: Int, index: Int)] = []
        for (index, item) in items.enumerated() {
            let candidate = fold(name(item))
            let rank: Int
            if candidate == wanted {
                rank = 0
            } else if candidate.hasPrefix(wanted) {
                rank = 1
            } else if candidate.contains(wanted) {
                rank = 2
            } else if keepsUnmatched {
                rank = 3
            } else {
                continue
            }
            ranked.append((rank, index))
        }
        return ranked.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(limit).map { items[$0.index] }
    }

    /// Lowercased, without accents or the spaces at either end.
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first of each ID, in order.
    public static func unique<Item: Identifiable>(_ items: [Item]) -> [Item] where Item.ID == String {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// The artists of the recent albums, in their order, that the library lists; at most 20. A combined
    /// name's album brings each of its names (they share its ID, `Artist.listKey`).
    public static func recentArtists(_ lists: SavedLibrary.Lists) -> [Artist] {
        let byID = Dictionary(grouping: lists.artists, by: \.id)
        let ids = lists.latestAlbums.compactMap(\.artistID)
        var seenIDs = Set<String>()
        var seenKeys = Set<String>()
        let artists = ids.filter { seenIDs.insert($0).inserted }
            .flatMap { byID[$0] ?? [] }
            .filter { seenKeys.insert($0.listKey).inserted }
        return Array(artists.prefix(20))
    }
}

// `PlaylistEntity` and its query are `SharedKit`'s (C40): the Playlist widget offers them too.
extension PlaylistEntity {
    public nonisolated init(_ playlist: Playlist) {
        self.init(id: playlist.id, name: playlist.name)
    }
}
