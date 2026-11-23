import Foundation

/// A mark in a song's or album's name that says which version it is ("(Live)", "- Remastered 2011",
/// "(Deluxe Edition)"). Taken out of the name before names are compared, and compared on their own.
public enum VersionMark: String, Sendable, Hashable, Codable, CaseIterable {
    case live, acoustic, demo, remix, instrumental, edit, mono, remaster
    /// "Deluxe", "Expanded", "Anniversary Edition", "Bonus Track": the same recordings, more of them.
    case edition
}

/// The name rules of the import (C75, carried over from C31): names made plain so the same song,
/// album or artist is found however the source and the server write it.
///
/// Plain: lower case; accents, width and punctuation dropped; "&" and "+" read as "and"; a leading
/// "the" dropped; "(feat. …)", "feat. …" and "(with …)" dropped; version marks taken out (`VersionMark`);
/// an album's " - Single" and " - EP" dropped. A bracketed or " - " part that isn't one of these stays in
/// the name ("(Don't Fear) The Reaper", "Song - Part 2").
public enum ImportNames {
    /// The key a song's title is compared by.
    public static func titleKey(_ title: String) -> String {
        compact(parse(title, isAlbum: false).core)
    }

    /// The version marks in a song's title.
    public static func titleMarks(_ title: String) -> Set<VersionMark> {
        parse(title, isAlbum: false).marks
    }

    /// The key an album's title is compared by.
    public static func albumKey(_ title: String) -> String {
        compact(parse(title, isAlbum: true).core)
    }

    /// The version marks in an album's title.
    public static func albumMarks(_ title: String) -> Set<VersionMark> {
        parse(title, isAlbum: true).marks
    }

    /// The key an artist's whole name is compared by.
    public static func artistKey(_ name: String) -> String {
        compact(fold(name))
    }

    /// The names in an artist credit ("A, B & C feat. D" is four), each as its key. A name of its own
    /// with a comma or "&" in it ("Tyler, the Creator") also matches whole, by `artistKey`.
    public static func artistParts(_ name: String) -> [String] {
        var text = " " + fold(name) + " "
        for separator in [" featuring ", " feat. ", " feat ", " ft. ", " with ", " & ", " + ", ",", ";", " / "] {
            text = text.replacingOccurrences(of: separator, with: "\u{1}")
        }
        return text.split(separator: "\u{1}").map { compact(String($0)) }.filter { !$0.isEmpty }
    }

    /// Whether a source's artist credit names one of the server's artists: the whole names the same, or
    /// one name shared ("A & B" and "A").
    public static func artistsMatch(_ source: String, _ candidates: [String]) -> Bool {
        let whole = artistKey(source)
        guard !whole.isEmpty else { return false }
        let parts = Set(artistParts(source))
        for candidate in candidates {
            if artistKey(candidate) == whole { return true }
            if !parts.isDisjoint(with: artistParts(candidate)) { return true }
        }
        return false
    }

    /// The words a server search is asked with: the plain title (marks and "feat." dropped) and the
    /// first artist's name, with spaces kept.
    public static func searchWords(_ text: String, isAlbum: Bool = false) -> String {
        words(parse(text, isAlbum: isAlbum).core)
    }

    /// The first artist of a credit, as search words.
    public static func firstArtistWords(_ name: String) -> String {
        var text = fold(name)
        for separator in [" featuring ", " feat. ", " feat ", " ft. ", " with ", " & ", ",", ";", " / "] {
            if let range = text.range(of: separator) { text = String(text[..<range.lowerBound]) }
        }
        return words(text)
    }

    // MARK: - The rules

    /// Lower case, no accents, no width, typographic quotes as plain ones.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")
    }

    /// Letters and digits only (any script), "&" and "+" read as "and", a leading "the" dropped. Falls
    /// back to the folded text when nothing is left (a name of symbols only).
    static func compact(_ text: String) -> String {
        var spaced = text.replacingOccurrences(of: "&", with: " and ").replacingOccurrences(of: "+", with: " and ")
        spaced = spaced.trimmingCharacters(in: .whitespaces)
        if spaced.hasPrefix("the ") { spaced.removeFirst(4) }
        let kept = String(spaced.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        return kept.isEmpty ? text.trimmingCharacters(in: .whitespaces) : kept
    }

    /// Letters and digits with single spaces between the words, for a search.
    static func words(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(scalars).split(separator: " ").joined(separator: " ")
    }

    struct Parsed {
        var core: String
        var marks: Set<VersionMark>
    }

    /// Takes "feat." parts and version marks out of a name.
    static func parse(_ name: String, isAlbum: Bool) -> Parsed {
        var text = fold(name)
        var marks: Set<VersionMark> = []
        // Bracketed parts: dropped when they're a feature or a mark, else kept.
        for (open, close) in [(Character("("), Character(")")), (Character("["), Character("]"))] {
            var offset = 0
            while true {
                let characters = Array(text)
                guard offset < characters.count,
                      let start = characters[offset...].firstIndex(of: open),
                      let end = characters[(start + 1)...].firstIndex(of: close) else { break }
                let inside = String(characters[(start + 1)..<end])
                switch classify(inside, isAlbum: isAlbum) {
                case .kept:
                    offset = end + 1
                    continue
                case .mark(let mark):
                    marks.insert(mark)
                case .feature, .dropped:
                    break
                }
                text = String(characters[..<start]) + String(characters[(end + 1)...])
                offset = start
            }
        }
        // " - Remastered 2011", " - Live", " - Single": the parts after a spaced dash, from the end.
        dashes: while let dash = text.range(of: " - ", options: .backwards) {
            switch classify(String(text[dash.upperBound...]), isAlbum: isAlbum) {
            case .kept:
                break dashes
            case .mark(let mark):
                marks.insert(mark)
            case .feature, .dropped:
                break
            }
            text = String(text[..<dash.lowerBound])
        }
        // "Song feat. Someone" without brackets.
        for marker in [" featuring ", " feat. ", " feat ", " ft. "] {
            if let range = text.range(of: marker) { text = String(text[..<range.lowerBound]) }
        }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return Parsed(core: trimmed.isEmpty ? fold(name) : trimmed, marks: marks)
    }

    enum PartKind {
        case feature, mark(VersionMark), dropped, kept
    }

    /// What a bracketed or dashed part of a name is.
    static func classify(_ part: String, isAlbum: Bool) -> PartKind {
        let part = part.trimmingCharacters(in: .whitespaces)
        let wordList = words(part).split(separator: " ").map(String.init)
        let wordSet = Set(wordList)
        guard let first = wordList.first else { return .kept }
        if ["feat", "featuring", "ft", "with"].contains(first) { return .feature }
        if part.contains("remaster") { return .mark(.remaster) }
        if isAlbum, wordList == ["single"] || wordList == ["ep"] { return .dropped }
        if wordSet.contains("live") { return .mark(.live) }
        if wordSet.contains("acoustic") || wordSet.contains("unplugged") { return .mark(.acoustic) }
        if wordSet.contains("demo") { return .mark(.demo) }
        if wordSet.contains("instrumental") { return .mark(.instrumental) }
        if wordSet.contains("remix") || wordSet.contains("mix") || wordSet.contains("rmx") { return .mark(.remix) }
        if wordSet.contains("edit") { return .mark(.edit) }
        if wordSet.contains("mono") { return .mark(.mono) }
        if !wordSet.isDisjoint(with: ["deluxe", "expanded", "anniversary", "bonus", "edition", "special"]) {
            return .mark(.edition)
        }
        // "2011 Version" and the like: a year with "version" is a remaster in all but name.
        if wordSet.contains("version"), wordList.contains(where: { $0.count == 4 && Int($0) != nil }) {
            return .mark(.remaster)
        }
        return .kept
    }
}
