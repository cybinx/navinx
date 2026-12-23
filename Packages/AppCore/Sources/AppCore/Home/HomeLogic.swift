import Foundation
import SubsonicKit

/// Home's chips, in Flutter's order.
public nonisolated enum HomeCategory: CaseIterable, Hashable, Sendable {
    case all, music, madeForYou, playlists

    public var title: String {
        switch self {
        case .all: "All"
        case .music: "Music"
        case .madeForYou: "Made For You"
        case .playlists: "Playlists"
        }
    }

    public var showsMusic: Bool { self == .all || self == .music }
    public var showsMadeForYou: Bool { self == .all || self == .madeForYou }
    public var showsPlaylists: Bool { self == .all || self == .playlists }
}

/// Home's recommended rows, ranked away from the main thread and kept until `key` changes.
public nonisolated struct HomeFeed: Sendable, Equatable {
    public var mixes: [SongMix] = []
    public var personalized: [Song] = []
    public var replayPicks: [Song] = []
    public var heavyRotation: [Song] = []

    public init(mixes: [SongMix] = [], personalized: [Song] = [], replayPicks: [Song] = [], heavyRotation: [Song] = []) {
        self.mixes = mixes
        self.personalized = personalized
        self.replayPicks = replayPicks
        self.heavyRotation = heavyRotation
    }

    /// Flutter's sizes. With recommendations switched off, all four rows go. The rows' random nudges
    /// come from `seed`, so the same seed, plays and songs give the same rows (N78, D302).
    public static func make(data: RecommendationData, songs: [Song], hour: Int, seed: FeedSeed) -> HomeFeed {
        guard data.isEnabled, !songs.isEmpty else { return HomeFeed() }
        return HomeFeed(
            mixes: data.mixes(songs, hour: hour, seed: seed),
            personalized: data.tailoredFeed(songs, limit: 12, hour: hour, seed: seed),
            replayPicks: data.replayPicks(songs, limit: 10),
            heavyRotation: data.heavyRotation(songs, limit: 10, hour: hour)
        )
    }

    /// Enough songs to fill every row (the longest takes 20; the server's random batch is 50).
    public static let enoughSongs = 50

    /// The rows are ranked again when this changes (Flutter `_computeRandomKey`, held still by N78, D302):
    /// on a new seed (a new day, another account, a pull to refresh), on new plays, and as the library
    /// arrives only while it's too small to fill the rows and once more when it's whole. Songs
    /// arriving during the first sync, or added to a whole library, don't reshuffle the rows.
    ///
    /// `isLibraryWhole`: the songs are the synced library, not the random batch or a first sync's part.
    public static func key(data: RecommendationData, songCount: Int, isLibraryWhole: Bool, seed: FeedSeed) -> String {
        guard data.isEnabled, songCount > 0 else { return "" }
        let library = songCount < enoughSongs ? "few\(songCount)" : isLibraryWhole ? "whole" : "part"
        return "\(library)_\(seed.value)_\(data.profiles.count)_\(data.recentlyPlayed.count)_\(data.recentlyPlayed.first ?? "")"
    }
}

/// The Home feed's randomness, fixed for a day and an account (N78, D302): the same day, plays and
/// library give the same rows; a pull to refresh moves to the next seed.
///
/// Each song's nudge in each row is drawn from the seed and the song's own ID, not from its place in
/// the list, so a few more songs leave the others' nudges, and mostly the picks, where they were.
public nonisolated struct FeedSeed: Sendable, Equatable {
    public let value: UInt64

    public init(value: UInt64) { self.value = value }

    /// The local calendar date, the account, and the pulls to refresh this session.
    public init(day: Date, account: String, refreshes: Int = 0, calendar: Calendar = .current) {
        let date = calendar.dateComponents([.year, .month, .day], from: day)
        value = Self.stableHash("\(date.year ?? 0)-\(date.month ?? 0)-\(date.day ?? 0)|\(account)|\(refreshes)")
    }

    /// In 0..<1, the same for the same seed, row and song in every launch.
    public func noise(row: String, songID: String) -> Double {
        let mixed = Self.scramble(Self.scramble(value ^ Self.stableHash(row)) ^ Self.stableHash(songID))
        return Double(mixed >> 11) / Double(UInt64(1) << 53)
    }

    /// FNV-1a: Swift's `Hasher` changes with every launch.
    private static func stableHash(_ text: String) -> UInt64 {
        text.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3 }
    }

    /// SplitMix64's finish.
    private static func scramble(_ input: UInt64) -> UInt64 {
        var x = input &+ 0x9e37_79b9_7f4a_7c15
        x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
        x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
        return x ^ (x >> 31)
    }
}
