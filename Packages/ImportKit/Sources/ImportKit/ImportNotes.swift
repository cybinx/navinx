import Foundation

/// The one-time offer after a first sign-in (D254): "Bring your music over". Asked once per account (a
/// hash of its address and username, no names), never again once answered, nor for an account that has
/// used the import. Kept in the app's settings.
public struct ImportOfferMemory {
    public static let key = "import_offer_accounts"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Answered ("Import Music…" or "Not now"), or the import was used.
    public func isSettled(_ account: String) -> Bool {
        (defaults.stringArray(forKey: Self.key) ?? []).contains(account)
    }

    public func settle(_ account: String) {
        var accounts = defaults.stringArray(forKey: Self.key) ?? []
        guard !accounts.contains(account) else { return }
        accounts.append(account)
        defaults.set(accounts, forKey: Self.key)
    }

    /// Only after an account's first sign-in on this phone, never in a run that keeps it away (UI tests and
    /// pictures that didn't ask for it), and once.
    public func shouldOffer(account: String, isFirstSignIn: Bool, isSuppressed: Bool) -> Bool {
        isFirstSignIn && !isSuppressed && !isSettled(account)
    }
}

/// The quiet note after a library sync (D255): how much of the Missing Music list is surely on the server
/// now, each song once (one in two playlists is one song), and whether to say so.
public struct MissingArrivalNote: Sendable, Hashable {
    public var songs = 0
    public var albums = 0
    public var artists = 0

    public init(songs: Int = 0, albums: Int = 0, artists: Int = 0) {
        self.songs = songs
        self.albums = albums
        self.artists = artists
    }

    /// The sure arrivals in a list against the saved library (no server call). Close ones aren't counted:
    /// they wait for the user's yes in Check Again.
    public init(_ list: MissingList, index: CatalogIndex) {
        let kinds = Dictionary(list.groups.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        var songs = Set<String>()
        for arrival in list.arrivals(in: index) where !arrival.isClose {
            switch kinds[arrival.group] {
            case .playlist, .savedSongs: songs.insert(ImportPlan.songKey(arrival.entry))
            case .albums: albums += 1
            case .artists: artists += 1
            case nil: break
            }
        }
        self.songs = songs.count
    }

    public var total: Int { songs + albums + artists }

    /// Shown once per sync, when something has arrived and the count isn't the one last shown.
    public static func shouldShow(_ count: Int, lastShown: Int?) -> Bool {
        count > 0 && count != lastShown
    }

    /// "5 missing songs are on your server now", "1 missing album is on your server now".
    public var text: String {
        var things: [String] = []
        if songs > 0 { things.append(ImportPlan.count(songs, "song")) }
        if albums > 0 { things.append(ImportPlan.count(albums, "album")) }
        if artists > 0 { things.append(ImportPlan.count(artists, "artist")) }
        guard !things.isEmpty else { return "" }
        return "\(ImportPlan.join(things).replacingFirstNumber(with: "missing")) \(total == 1 ? "is" : "are") on your server now"
    }
}

private extension String {
    /// "5 songs and 1 album" → "5 missing songs and 1 album".
    func replacingFirstNumber(with word: String) -> String {
        guard let space = firstIndex(of: " ") else { return self }
        return "\(self[..<space]) \(word)\(self[space...])"
    }
}
