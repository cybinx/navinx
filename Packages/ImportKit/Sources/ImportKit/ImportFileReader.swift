import Foundation

/// Reads what the user picked in the file picker (C75): a ZIP, a folder, or single JSON and CSV files,
/// into one `ImportedLibrary`. Everything stays on the phone. Spotify's JSON files are known by what
/// they hold (`SpotifyDataReader`), CSV files by their header (`PlaylistCSVReader`); other files are
/// passed over. In a ZIP or a folder only Spotify's library and playlist files are opened when they are
/// there by their usual names (so its other files, such as payments or listening history, are never
/// read); when none is, every JSON file is tried.
public enum ImportFileReader {
    public enum Failure: Error, Sendable, Hashable {
        /// Nothing in what was picked held a playlist, a song, an album or an artist.
        case nothingFound
        /// A ZIP that is damaged or cut short.
        case damagedArchive
        /// A ZIP packed in a way this reader doesn't open (encrypted, split, another method).
        case unsupportedArchive
        /// A file, or everything together, is bigger than the limits.
        case tooLarge
        /// A file couldn't be opened (gone, or no permission).
        case unreadable
    }

    public struct Limits: Sendable, Hashable {
        /// One JSON or CSV file outside a ZIP.
        public var fileBytes = 64 << 20
        /// Files looked at inside a picked folder (and its folders).
        public var folderFiles = 5_000
        public var archive = ZipArchive.Limits.standard

        public init() {}
    }

    /// Reads `urls`, each a ZIP, a folder, or a file. Picked files' security-scoped access is opened
    /// and closed here.
    public static func read(_ urls: [URL], limits: Limits = Limits()) throws -> ImportedLibrary {
        var files: [(name: String, data: Data)] = []
        var total = 0
        func add(_ name: String, _ data: Data) throws {
            total += data.count
            guard total <= limits.archive.totalBytes else { throw Failure.tooLarge }
            files.append((name, data))
        }

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder {
                for file in try folderFiles(url, limits: limits) {
                    if file.pathExtension.lowercased() == "zip" {
                        for entry in try archiveFiles(file, limits: limits) { try add(entry.name, entry.data) }
                    } else {
                        try add(file.lastPathComponent, try contents(of: file, limits: limits))
                    }
                }
            } else if url.pathExtension.lowercased() == "zip" {
                for entry in try archiveFiles(url, limits: limits) { try add(entry.name, entry.data) }
            } else {
                try add(url.lastPathComponent, try contents(of: url, limits: limits))
            }
        }
        return try library(from: files)
    }

    /// The library in already-opened files: name and contents.
    public static func library(from files: [(name: String, data: Data)]) throws -> ImportedLibrary {
        var spotify: ImportedLibrary?
        var csv: ImportedLibrary?
        for file in files {
            switch kind(of: file.name) {
            case .json:
                if let read = SpotifyDataReader.read(file.data, fileName: file.name) {
                    if spotify == nil { spotify = read } else { spotify?.merge(read) }
                }
            case .csv:
                if let read = try? PlaylistCSVReader.read(file.data, fileName: file.name) {
                    if csv == nil { csv = read } else { csv?.merge(read) }
                }
            case nil:
                continue
            }
        }
        // Spotify's download names the whole reading; CSV playlists picked with it join it.
        let library: ImportedLibrary
        switch (spotify, csv) {
        case (var both?, let other?): both.merge(other); library = both
        case (let one?, nil), (nil, let one?): library = one
        case (nil, nil): throw Failure.nothingFound
        }
        guard !library.isEmpty else { throw Failure.nothingFound }
        return library
    }

    // MARK: - Picking the files

    enum Kind { case json, csv }

    static func kind(of name: String) -> Kind? {
        let file = (name as NSString).lastPathComponent
        guard !file.hasPrefix("."), !name.contains("__MACOSX/") else { return nil }
        switch (file as NSString).pathExtension.lowercased() {
        case "json": return .json
        case "csv", "tsv": return .csv
        default: return nil
        }
    }

    /// Spotify's library and playlist files by their usual names: `YourLibrary.json`, `Playlist1.json`.
    static func isUsualSpotifyName(_ name: String) -> Bool {
        let file = ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        guard (name as NSString).pathExtension.lowercased() == "json" else { return false }
        if file == "yourlibrary" { return true }
        guard file.hasPrefix("playlist") else { return false }
        return file.dropFirst("playlist".count).allSatisfy(\.isNumber)
    }

    /// From many names, the ones to open: every CSV, and Spotify's usual JSON files when one is there,
    /// else every JSON file.
    static func wanted(_ names: [String]) -> Set<String> {
        let json = names.filter { kind(of: $0) == .json }
        let usual = json.filter(isUsualSpotifyName)
        let csv = names.filter { kind(of: $0) == .csv }
        return Set(csv + (usual.isEmpty ? json : usual))
    }

    private static func archiveFiles(_ url: URL, limits: Limits) throws -> [(name: String, data: Data)] {
        do {
            let archive = try ZipArchive(url: url, limits: limits.archive)
            let wanted = wanted(archive.entries.filter { !$0.isDirectory }.map(\.path))
            return try archive.read { wanted.contains($0.path) }
                .map { (name: $0.entry.path, data: $0.data) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch let failure as ZipArchive.Failure {
            switch failure {
            case .damaged: throw Failure.damagedArchive
            case .unsupported: throw Failure.unsupportedArchive
            case .tooLarge: throw Failure.tooLarge
            }
        } catch {
            throw Failure.unreadable
        }
    }

    /// The JSON, CSV and ZIP files in a folder and its folders, the wanted ones only, in name order.
    private static func folderFiles(_ folder: URL, limits: Limits) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { throw Failure.unreadable }
        var found: [URL] = []
        var looked = 0
        for case let file as URL in walker {
            looked += 1
            guard looked <= limits.folderFiles else { throw Failure.tooLarge }
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            if kind(of: file.path) != nil || file.pathExtension.lowercased() == "zip" { found.append(file) }
        }
        let wanted = wanted(found.map(\.path))
        return found
            .filter { $0.pathExtension.lowercased() == "zip" || wanted.contains($0.path) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func contents(of url: URL, limits: Limits) throws -> Data {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= limits.fileBytes else { throw Failure.tooLarge }
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw Failure.unreadable
        }
    }
}
