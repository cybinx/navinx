import Foundation

/// Why a song stopped for a reason that isn't the network's (N108, D406): it stays stopped (D365), and the app
/// says so.
public enum SongFailure: Sendable, Equatable {
    /// Nothing more is known: a damaged file, a server's error, a server that can't convert it.
    case unplayable
    /// Offline, a downloaded song whose format the app doesn't read: online, the server converts it.
    case needsServer

    /// What the app shows.
    public var message: String {
        switch self {
        case .unplayable: "Couldn't play this song"
        case .needsServer: "This song's format can't play offline"
        }
    }
}

/// Whether a downloaded song's file is one the app's own engine plays (N108, D405; since N97 the engine is asked,
/// not the system: it's the only player left, and it reads no Ogg, Opus, WMA, APE, WavPack or DSD from a file).
enum DownloadedFormat {
    /// The listing doesn't name a format the engine reads, and neither do the file's first bytes. A listing that
    /// does is believed: the engine gives the file back if it's wrong (`PlayerModel.standIn`).
    static func isUnreadable(_ file: URL, suffix: String?, contentType: String?) -> Bool {
        guard AudioContainer.named(suffix: suffix, contentType: contentType) == nil else { return false }
        guard let head = AudioContainer.head(ofFile: file) else { return false }
        return AudioContainer.sniff(head) == nil
    }
}

/// Downloaded files the engine couldn't play, whatever their listing says (damage, an unusual codec inside a format it
/// reads; N97): while the server can be reached, such a song goes straight to it, with no failed open first. For
/// the session, and only until the file changes (downloaded again).
struct UnplayableFiles {
    private var seen: [URL: Date?] = [:]

    mutating func note(_ file: URL) {
        if seen.count >= 500 { seen.removeAll() }
        seen[file] = .some(Self.changed(file))
    }

    func contains(_ file: URL) -> Bool {
        guard let noted = seen[file] else { return false }
        return noted == Self.changed(file)
    }

    private static func changed(_ file: URL) -> Date? {
        // Through `FileManager`: a URL keeps the values it has read.
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }
}
