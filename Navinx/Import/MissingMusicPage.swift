import ImportKit
import SwiftUI

/// Missing Music (C75, D255): what an import couldn't find on the server, by artist and album, with what
/// each belongs to. Check Again (one confirm before anything is added), Share the List, Remove one or
/// all (the user's "it's OK to miss these"). From the import's page while the list holds anything.
struct MissingMusicPage: View {
    @Environment(AccountModel.self) private var account

    @State private var missing = MissingMusicModel()
    @State private var checking = false
    @State private var confirmingRemoveAll = false
    /// Check Again by itself: what it found (N84, D332).
    @State private var autoNote = MissingAutoChecker.foundNothingNote

    var body: some View {
        let sections = MissingRows.sections(missing.list)
        ScrollView {
            VStack(spacing: 24) {
                PageTitle("Missing Music")
                    .padding(.bottom, -16)
                Text(summary)
                    .importNote()
                    .accessibilityIdentifier("missingSummary")
                // N84 (D332): Check Again by itself, quietly.
                if !missing.list.isEmpty {
                    Text(autoNote)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, -12)
                        .accessibilityIdentifier("missingAutoNote")
                }
                SettingsSection(title: "THE LIST") {
                    SettingsRow(title: "Check Again", subtitle: "Look for these on your server", action: { checking = true }) {
                        SettingsGlyph.accent("arrow.clockwise")
                    } trailing: {
                        ImportChevron()
                    }
                    .disabled(account.client == nil)
                    .accessibilityIdentifier("missingCheckAgain")
                    SettingsRule()
                    ShareLink(item: missing.list.sharedText()) {
                        HStack(spacing: 16) {
                            SettingsGlyph("square.and.arrow.up", colors: gradient(0x007AFF, 0x5AC8FA))
                            SettingsLabels(title: "Share the List", subtitle: "As text, for whoever runs your server")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minHeight: 48)
                        .contentShape(.rect)
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("missingShare")
                    SettingsRule()
                    SettingsRow(title: "Remove All", titleColor: Color(hex: 0xFF3B30), action: { confirmingRemoveAll = true }) {
                        SettingsGlyph("trash", colors: gradient(0xFF3B30, 0xFF453A))
                    }
                    .accessibilityIdentifier("missingRemoveAll")
                }
                ForEach(sections, id: \.artist) { section in
                    SettingsSection(title: section.artist.uppercased()) {
                        ForEach(section.rows) { row in
                            if row.id != section.rows.first?.id { SettingsRule(indent: 16) }
                            HStack(spacing: 12) {
                                SettingsLabels(title: row.title, subtitle: row.subtitle)
                                Menu {
                                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                                        missing.update { list in row.entryIDs.forEach { list.remove(entry: $0) } }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Palette.secondaryText)
                                        .frame(width: 32, height: 32)
                                        .contentShape(.rect)
                                }
                                .accessibilityLabel("More for \(row.title)")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .background(Palette.background)
        .ownPageTitle("Missing Music")
        .task {
            missing.load(account: account.active?.accountKey.mark)
            autoNote = MissingAutoChecker.note(account: account.active?.accountKey.mark)
        }
        // Check Again by itself (or another page) changed the list.
        .onReceive(NotificationCenter.default.publisher(for: MissingMusicModel.changed)) { notice in
            guard MissingMusicModel.isFor(notice, account: missing.account) else { return }
            missing.reload()
            autoNote = MissingAutoChecker.note(account: missing.account)
        }
        .sheet(isPresented: $checking) {
            MissingCheckSheet(missing: missing)
        }
        .alert("Remove all missing music?", isPresented: $confirmingRemoveAll) {
            Button("Cancel", role: .cancel) {}
            Button("Remove All", role: .destructive) {
                missing.update { $0.removeAll() }
                if let mark = missing.account { MissingAutoChecker.clearFound(account: mark) }
            }
        } message: {
            Text("Navinx stops looking for them. Nothing on your server changes.")
        }
    }

    private var summary: String {
        let counts = MissingRows.counts(missing.list)
        var things: [String] = []
        if counts.songs > 0 { things.append(SettingsFormat.songs(counts.songs).lowercased()) }
        if counts.albums > 0 { things.append(SettingsFormat.count(counts.albums, "album")) }
        if counts.artists > 0 { things.append(SettingsFormat.count(counts.artists, "artist")) }
        guard !things.isEmpty else {
            return missing.list.isEmpty ? "Nothing is missing." : "Everything was found. Check Again writes what is left."
        }
        let list = ImportWords.join(things)
        let isOne = counts.songs + counts.albums + counts.artists == 1
        return "\(list.prefix(1).uppercased() + list.dropFirst()) \(isOne ? "isn't" : "aren't") on your server yet. Navinx remembers \(isOne ? "it" : "them") here, on this iPhone."
    }
}

/// The list's rows: one per song, album or artist (however many places it belongs to), by artist.
enum MissingRows {
    struct Row: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let entryIDs: [UUID]
    }

    struct Section {
        let artist: String
        let rows: [Row]
    }

    static func sections(_ list: MissingList) -> [Section] {
        struct Gathered {
            var artist: String
            var title: String
            var album: String?
            var kind: MissingGroup.Kind
            var belongs: [String] = []
            var entryIDs: [UUID] = []
        }
        var gathered: [String: Gathered] = [:]
        var order: [String] = []
        for group in list.groups {
            let belongs = group.kind == .playlist ? group.name : groupTitle(group)
            for entry in group.missing {
                let kind: MissingGroup.Kind = group.kind == .playlist ? .savedSongs : group.kind
                let artist = group.kind == .artists ? entry.title : entry.artist
                let key = "\(kind.rawValue)\u{0}\(artist.lowercased())\u{0}\(entry.title.lowercased())\u{0}\((entry.album ?? "").lowercased())"
                if gathered[key] == nil {
                    gathered[key] = Gathered(artist: artist, title: entry.title, album: entry.album, kind: kind)
                    order.append(key)
                }
                if !(gathered[key]!.belongs.contains(belongs)) { gathered[key]!.belongs.append(belongs) }
                gathered[key]!.entryIDs.append(entry.id)
            }
        }
        let byArtist = Dictionary(grouping: order.compactMap { key in gathered[key].map { (key, $0) } }) { item in
            item.1.artist.isEmpty ? "Unknown Artist" : item.1.artist
        }
        return byArtist.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { artist in
            let rows = byArtist[artist]!.sorted { first, second in
                let a = (first.1.album ?? "", first.1.title), b = (second.1.album ?? "", second.1.title)
                if a.0 != b.0 { return a.0.localizedStandardCompare(b.0) == .orderedAscending }
                return a.1.localizedStandardCompare(b.1) == .orderedAscending
            }.map { key, item in
                let what: String
                switch item.kind {
                case .albums: what = "Album"
                case .artists: what = "Artist"
                case .playlist, .savedSongs: what = item.album ?? ""
                }
                let subtitle = [what, "In " + ImportWords.join(item.belongs)].filter { !$0.isEmpty }.joined(separator: " · ")
                return Row(id: key, title: item.kind == .artists ? "All of their music" : item.title, subtitle: subtitle, entryIDs: item.entryIDs)
            }
            return Section(artist: artist, rows: rows)
        }
    }

    /// The distinct songs, albums and artists still missing.
    static func counts(_ list: MissingList) -> (songs: Int, albums: Int, artists: Int) {
        var songs = Set<String>(), albums = Set<String>(), artists = Set<String>()
        for group in list.groups {
            for entry in group.missing {
                let key = "\(entry.artist.lowercased())\u{0}\(entry.title.lowercased())\u{0}\((entry.album ?? "").lowercased())"
                switch group.kind {
                case .playlist, .savedSongs: songs.insert(key)
                case .albums: albums.insert(key)
                case .artists: artists.insert(key)
                }
            }
        }
        return (songs.count, albums.count, artists.count)
    }

    static func groupTitle(_ group: MissingGroup) -> String {
        switch group.kind {
        case .playlist: group.name
        case .savedSongs: ImportReview.likedTitle(group.source)
        case .albums: "Albums"
        case .artists: "Artists"
        }
    }
}

enum ImportWords {
    /// "a", "a and b", "a, b and c".
    static func join(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

// MARK: - Check Again

/// Matches the list against the server once more, shows what has arrived, and adds it after one confirm:
/// songs into their playlists at their old places, waiting playlists once complete, favourites.
private struct MissingCheckSheet: View {
    let missing: MissingMusicModel

    @Environment(AccountModel.self) private var account
    @Environment(LibraryModel.self) private var savedLibrary
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    private enum Phase { case checking, result, writing }
    @State private var phase: Phase = .checking
    @State private var arrivals: [Arrival] = []
    @State private var acceptedClose: Set<UUID> = []
    @State private var progress: (done: Int, total: Int) = (0, 0)

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .checking, .writing:
                    VStack(spacing: 16) {
                        if progress.total > 0 {
                            ProgressView(value: Double(progress.done), total: Double(progress.total)).padding(.horizontal, 48)
                        } else {
                            ProgressView()
                        }
                        Text(phase == .checking ? "Checking your server…" : "Adding to your server…")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .result:
                    result
                }
            }
            .background(Palette.background)
            .navigationTitle("Check Again")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if phase != .writing {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
            }
        }
        .interactiveDismissDisabled(phase == .writing)
        .task { await check() }
    }

    private var sure: [Arrival] { arrivals.filter { !$0.isClose } }
    private var close: [Arrival] { arrivals.filter(\.isClose) }

    /// The list as it would be after the yes, and what that writes.
    private var preview: (list: MissingList, writes: [MissingWrite]) {
        var list = missing.list
        list.take(sure + close.filter { acceptedClose.contains($0.id) })
        return (list, list.writes())
    }

    private var result: some View {
        let preview = preview
        return ScrollView {
            VStack(spacing: 24) {
                Text(headline)
                    .importNote()
                    .accessibilityIdentifier("missingCheckHeadline")
                if !sure.isEmpty {
                    SettingsSection(title: "ON YOUR SERVER NOW") {
                        ForEach(sure) { arrival in
                            if arrival.id != sure.first?.id { SettingsRule(indent: 16) }
                            SettingsRow(title: arrival.entry.title, subtitle: belongs(arrival)) { EmptyView() }
                        }
                    }
                }
                if !close.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsSection(title: "CLOSE MATCHES") {
                            ForEach(close) { arrival in
                                if arrival.id != close.first?.id { SettingsRule(indent: 16) }
                                SettingsSwitchRow(
                                    title: arrival.entry.title,
                                    subtitle: "On your server: \(arrival.foundTitle) · \(arrival.reason.shownText)",
                                    isOn: Binding(
                                        get: { acceptedClose.contains(arrival.id) },
                                        set: { on in if on { acceptedClose.insert(arrival.id) } else { acceptedClose.remove(arrival.id) } }
                                    )
                                )
                            }
                        }
                        Text("Another version of these is on your server. Switch on the ones to take.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 32)
                    }
                }
                let waiting = stillWaiting(preview.list)
                if !waiting.isEmpty {
                    Text(waiting)
                        .importNote()
                }
            }
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom) {
            if preview.writes.isEmpty {
                ImportBottomBar(title: "Done", isEnabled: true, note: nil, identifier: "missingCheckDone") {
                    // Arrivals for parts that still wait are kept as found; nothing is written.
                    if !sure.isEmpty { missing.update { $0.take(sure) } }
                    dismiss()
                }
            } else {
                ImportBottomBar(title: Self.confirmTitle(preview.writes), isEnabled: account.client != nil, note: "Nothing on your server is deleted.", identifier: "missingCheckConfirm") {
                    write()
                }
            }
        }
    }

    private var headline: String {
        let count = sure.count + close.count
        if count == 0 { return "Nothing new on your server yet." }
        return count == 1 ? "1 is on your server now." : "\(count) are on your server now."
    }

    private func belongs(_ arrival: Arrival) -> String {
        guard let group = missing.list.groups.first(where: { $0.id == arrival.group }) else { return arrival.entry.artist }
        let detail = group.kind == .artists ? "Artist" : arrival.entry.artist
        return [detail, "In " + MissingRows.groupTitle(group)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "“Road Trip” waits for 2 more songs."
    private func stillWaiting(_ list: MissingList) -> String {
        list.groups.filter { $0.waits && !$0.missing.isEmpty && $0.entries.contains { !$0.isMissing } }
            .map { "\u{201C}\(MissingRows.groupTitle($0))\u{201D} waits for \($0.missing.count) more." }
            .joined(separator: " ")
    }

    /// "Add 5 songs to playlists and 1 album to favourites".
    static func confirmTitle(_ writes: [MissingWrite]) -> String {
        var inserted = 0, made = 0, songs = 0, albums = 0, artists = 0
        for write in writes {
            switch write {
            case .insert: inserted += write.count
            case .create: made += 1
            case .favouriteSongs: songs += write.count
            case .favouriteAlbums: albums += write.count
            case .favouriteArtists: artists += write.count
            }
        }
        var parts: [String] = []
        if made > 0 { parts.append("make \(SettingsFormat.count(made, "playlist"))") }
        if inserted > 0 { parts.append("add \(SettingsFormat.songs(inserted).lowercased()) to playlists") }
        var favourites: [String] = []
        if songs > 0 { favourites.append(SettingsFormat.songs(songs).lowercased()) }
        if albums > 0 { favourites.append(SettingsFormat.count(albums, "album")) }
        if artists > 0 { favourites.append(SettingsFormat.count(artists, "artist")) }
        if !favourites.isEmpty { parts.append("add \(ImportWords.join(favourites)) to favorites") }
        let text = ImportWords.join(parts)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private func check() async {
        await savedLibrary.loadLibraryIfNeeded()
        let index = await ImportCatalog.index(songs: savedLibrary.allSongs, albums: savedLibrary.allAlbums, artists: savedLibrary.artists)
        let search = account.client.map { ImportServerLink(client: $0) }
        // The same matching as one song's tap on its playlist's page (C79).
        let found = await MissingAdding.arrivals(of: missing.list, savedLibrary: index, search: search) { done, total in
            await MainActor.run { progress = (done, total) }
        }
        guard !Task.isCancelled else { return }
        arrivals = found.arrivals
        progress = (0, 0)
        phase = .result
    }

    private func write() {
        guard let client = account.client else { return }
        let taken = sure + close.filter { acceptedClose.contains($0.id) }
        missing.update { $0.take(taken) }
        phase = .writing
        MissingMusicModel.writesUnderWay += 1
        Task {
            defer { MissingMusicModel.writesUnderWay -= 1 }
            var list = missing.list
            let outcome = await ImportWriting.run(&list, writer: ImportServerLink(client: client)) { done, total in
                await MainActor.run { progress = (done, total) }
            }
            missing.update { $0 = list }
            await savedLibrary.refreshPlaylists()
            if let failure = outcome.failures.first {
                toasts.show("\(failure.part): \(failure.message)")
            } else if let line = ImportOutcomeLines.lines(outcome).first {
                toasts.show(line, checkmark: true)
            }
            dismiss()
        }
    }
}
