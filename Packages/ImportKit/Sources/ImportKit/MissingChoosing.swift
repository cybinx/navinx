import Foundation

// C116: a remembered song replaced by one the user picks on the server, Check Again for one playlist,
// and the list shared with the server's own page in the Library.

extension MissingAdding {
    /// A song the user picked on the server for a remembered one ("Choose from Server…"): added as a sure
    /// arrival, at the remembered song's place.
    public static func chosen(songID: String, title: String, album: String?, for entry: MissingEntry, in group: MissingGroup) -> Arrival {
        Arrival(group: group.id, entry: entry, foundID: songID, foundTitle: title, foundAlbum: album, reason: .sameSong, isClose: false)
    }

    /// The playlist's songs with every one of `arrivals` in its place, for one write (Check Again on a
    /// playlist's page): each group's in the source's order, each after its neighbour as its grey row was.
    public static func placedAll(_ arrivals: [Arrival], groups: [MissingGroup], into songIDs: [String]) -> [String] {
        var songs = songIDs
        for group in groups {
            let mine = arrivals.filter { $0.group == group.id }
                .map { PlacedSong(entryID: $0.entry.id, songID: $0.foundID, position: $0.entry.position) }
            guard !mine.isEmpty else { continue }
            songs = MissingPlacement.placing(mine, group: group, into: songs)
        }
        return songs
    }

    /// Check Again's short result: "3 added, 2 to review, 4 still missing". The parts with nothing in them
    /// are left out, but for the first ("Nothing added").
    public static func summary(added: Int, toReview: Int, stillMissing: Int) -> String {
        var parts = [added == 0 ? "Nothing added" : "\(added) added"]
        if toReview > 0 { parts.append("\(toReview) to review") }
        if stillMissing > 0 { parts.append("\(stillMissing) still missing") }
        return parts.joined(separator: ", ")
    }
}

extension ImportNames {
    /// What "Choose from Server…" searches for at first: the title and the first artist as the source
    /// writes them, without the bracketed parts, a " - " ending or "feat." (words the server's songs may not
    /// have, and a search wants every word). A song with no artist keeps its title's " - " parts, which
    /// often name the artist; the dash itself goes.
    public static func searchPrompt(title: String, artist: String) -> String {
        var name = title
        for opener in [" (", " [", "(", "["] {
            if let range = name.range(of: opener), range.lowerBound > name.startIndex { name = String(name[..<range.lowerBound]) }
        }
        for marker in [" feat. ", " feat ", " ft. ", " featuring "] {
            if let range = name.range(of: marker, options: .caseInsensitive) { name = String(name[..<range.lowerBound]) }
        }
        var first = artist
        if artist.trimmingCharacters(in: .whitespaces).isEmpty {
            name = name.replacingOccurrences(of: " - ", with: " ")
        } else {
            if let range = name.range(of: " - "), range.lowerBound > name.startIndex { name = String(name[..<range.lowerBound]) }
            for separator in [", ", " & ", " feat. ", " feat ", " ft. ", " featuring ", " with ", " x ", " \u{2022} ", "; "] {
                if let range = first.range(of: separator, options: .caseInsensitive), range.lowerBound > first.startIndex {
                    first = String(first[..<range.lowerBound])
                }
            }
        }
        return [name, first].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The Missing Music list as the server's own page in the Library gets it (C116): every imported
/// playlist's songs still missing, as playlist name, title, artist, album and length only (no IDs, no
/// places, nothing about the phone), in parts small enough for one request each.
public enum MissingShare {
    /// The most one part's items may take, as JSON.
    public static let partLimit = 30_000

    /// One song: `[playlist, title, artist, album, seconds]` (album "" and seconds 0 when unknown).
    public static func items(of list: MissingList) -> [[String]] {
        list.groups.filter { $0.kind == .playlist }.flatMap { group in
            group.missing.sorted { $0.position < $1.position }.map { entry in
                [group.name, entry.title, entry.artist, entry.album ?? "", String(Int((entry.duration ?? 0).rounded()))]
            }
        }
    }

    /// The items as JSON arrays, each at most `limit` bytes (one item alone may pass it); one empty array
    /// for an empty list, so the server forgets what it had.
    public static func parts(of list: MissingList, limit: Int = partLimit) -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var parts: [String] = []
        var current: [String] = []
        var size = 2
        func close() {
            parts.append("[" + current.joined(separator: ",") + "]")
            current = []
            size = 2
        }
        for item in items(of: list) {
            guard let data = try? encoder.encode(item), let json = String(data: data, encoding: .utf8) else { continue }
            if !current.isEmpty, size + json.utf8.count + 1 > limit { close() }
            current.append(json)
            size += json.utf8.count + 1
        }
        if !current.isEmpty || parts.isEmpty { close() }
        return parts
    }

    /// The values of each request: the same `round` for all of them, the part's number from 1, how many
    /// there are, and its items.
    public static func requests(of list: MissingList, round: String = UUID().uuidString, limit: Int = partLimit) -> [[String: String]] {
        let all = parts(of: list, limit: limit)
        return all.enumerated().map { offset, items in
            ["round": round, "part": String(offset + 1), "parts": String(all.count), "items": items]
        }
    }
}
