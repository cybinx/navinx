import Foundation
import SubsonicKit

/// Whether a song is already on a playlist (Flutter's check before adding): the same ID, or the same
/// title and artist, ignoring case and outer spaces.
public nonisolated enum PlaylistMembership: Sendable {
    private static func normal(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The same song by title and artist, whatever its ID (another album's copy of it).
    private static func nameKey(_ song: Song) -> String { normal(song.title) + "\n" + normal(song.artist) }

    public static func contains(_ song: Song, in songs: [Song]) -> Bool {
        songs.contains {
            $0.id == song.id || (normal($0.title) == normal(song.title) && normal($0.artist) == normal(song.artist))
        }
    }

    /// The songs of `songs` a playlist holding `existing` doesn't have yet, each once, in order: by
    /// the same check as `contains` (C48: "Add all to playlist" skips what's already there).
    public static func missing(_ songs: [Song], from existing: [Song]) -> [Song] {
        var ids = Set(existing.map(\.id))
        var names = Set(existing.map(nameKey))
        return songs.filter { song in
            let key = nameKey(song)
            guard !ids.contains(song.id), !names.contains(key) else { return false }
            ids.insert(song.id)
            names.insert(key)
            return true
        }
    }

    /// Flutter's `songsCount`.
    public static func countText(_ count: Int?) -> String {
        switch count ?? 0 {
        case 0: "No songs"
        case 1: "1 song"
        case let count: "\(count) songs"
        }
    }
}
