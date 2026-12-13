import ImportKit
import SwiftUI

/// The import after the reading (C75 part A), one entry for every way in: choose what to bring, find it
/// on the server, answer the close matches, decide what happens to what is missing, then one confirm
/// writes it. Shown in a sheet over the import's page. Not in the Flutter app: the owner's own design,
/// built from Settings' rows and sections.
struct ImportFlowView: View {
    @Environment(AccountModel.self) private var account
    @Environment(LibraryModel.self) private var savedLibrary
    @Environment(\.dismiss) private var dismiss

    @State private var flow: ImportFlowModel
    @State private var missing = MissingMusicModel()
    @State private var confirmingCancel = false

    private let onFinished: (() -> Void)?

    init(library: ImportedLibrary, onFinished: (() -> Void)? = nil) {
        _flow = State(initialValue: ImportFlowModel(library: library))
        self.onFinished = onFinished
    }

    var body: some View {
        NavigationStack {
            Group {
                switch flow.step {
                case .choose: ImportChooseStep(flow: flow, isOnline: account.client != nil, onMatch: startMatching)
                case .matching: ImportProgressStep(flow: flow, isWriting: false)
                case .close: ImportCloseStep(flow: flow)
                case .review: ImportMissingStep(flow: flow, onConfirm: write)
                case .writing: ImportProgressStep(flow: flow, isWriting: true)
                case .done: ImportDoneStep(flow: flow, onDone: finish)
                }
            }
            .background(Palette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if flow.step != .writing && flow.step != .done {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) {
                            switch flow.step {
                            case .choose:
                                dismiss()
                            case .matching:
                                flow.cancelMatching()
                                dismiss()
                            default:
                                confirmingCancel = true
                            }
                        }
                        .accessibilityIdentifier("importCancel")
                    }
                }
            }
            .alert("Stop the import?", isPresented: $confirmingCancel) {
                Button("Keep Going", role: .cancel) {}
                Button("Stop", role: .destructive) { dismiss() }
            } message: {
                Text("Nothing has been written to your server.")
            }
        }
        .interactiveDismissDisabled(flow.step != .choose && flow.step != .done)
        .task { missing.load(account: account.active?.accountKey.mark) }
    }

    private var title: String {
        switch flow.step {
        case .choose: "Choose"
        case .matching: "Finding Your Music"
        case .close: "Close Matches"
        case .review: "Review"
        case .writing: "Importing"
        case .done: "Done"
        }
    }

    private func finish() {
        dismiss()
        onFinished?()
    }

    private func startMatching() {
        guard let client = account.client else { return }
        flow.startMatching(client: client, library: savedLibrary)
    }

    private func write() {
        guard let client = account.client else { return }
        flow.write(client: client, missing: missing, library: savedLibrary, profile: account.active)
    }
}

// MARK: - Choose

/// What was read, each kind on or off, each playlist, album and artist in or out.
private struct ImportChooseStep: View {
    @Bindable var flow: ImportFlowModel
    let isOnline: Bool
    let onMatch: () -> Void

    private var library: ImportedLibrary { flow.library }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("Choose what to bring from \(library.source.shownName). Leaving something out changes nothing anywhere.")
                    .importNote()
                if library.unreadItems > 0 {
                    Text(library.unreadItems == 1
                         ? "1 item couldn't be read as a song (a podcast, an audiobook or a row with no title) and isn't brought."
                         : "\(library.unreadItems) items couldn't be read as songs (podcasts, audiobooks or rows with no title) and aren't brought.")
                        .importNote()
                }
                if !library.unreadPlaylists.isEmpty {
                    let count = library.unreadPlaylists.count
                    Text("\(SettingsFormat.count(count, "playlist")) you follow \(count == 1 ? "isn't" : "aren't") brought. \(ImportResultPage.followedNote)")
                        .importNote()
                }
                if !markable.isEmpty {
                    SettingsSection(title: "PLAYLISTS") {
                        let made = markable.filter { !flow.selection.favouritePlaylists.contains($0.id) }
                        if !made.isEmpty {
                            kindSwitch(.playlists, title: "Playlists", subtitle: SettingsFormat.count(made.count, "playlist"))
                            if flow.selection.kinds.contains(.playlists) {
                                SettingsRule()
                                let chosen = made.filter { !flow.selection.leftOutPlaylists.contains($0.id) }.count
                                pickRow("Choose Playlists", subtitle: chosen == made.count ? "All \(made.count) in" : "\(chosen) of \(made.count) in") {
                                    ImportPickPage(title: "Playlists", rows: made.map { ($0.id, $0.name, SettingsFormat.songs($0.songs.count)) }, leftOut: $flow.selection.leftOutPlaylists)
                                }
                            }
                            SettingsRule()
                        }
                        pickRow("Add to Favorites Instead", subtitle: favouritesSubtitle) {
                            ImportPickPage(
                                title: "Add to Favorites",
                                note: "A playlist switched on here isn't made: its songs are added to your favorites, with your liked songs.",
                                rows: markable.map { ($0.id, $0.name, SettingsFormat.songs($0.songs.count)) },
                                leftOut: notFavourites
                            )
                        }
                    }
                }
                if !library.savedSongs.isEmpty || !flow.selection.favouritePlaylists.isEmpty {
                    SettingsSection(title: "LIKED SONGS") {
                        kindSwitch(.savedSongs, title: ImportReview.likedTitle(library.source), subtitle: "\(SettingsFormat.songs(likedCount)), added to your favorites")
                    }
                }
                if let songs = libraryPlaylist {
                    SettingsSection(title: "LIBRARY SONGS") {
                        SettingsSwitchRow(
                            title: "Library Songs",
                            subtitle: "\(SettingsFormat.songs(songs.songs.count)) not in your favorites, made into the playlist \u{201C}\(songs.name)\u{201D}",
                            isOn: Binding(
                                get: { !flow.selection.leftOutPlaylists.contains(songs.id) },
                                set: { on in
                                    if on { flow.selection.leftOutPlaylists.remove(songs.id) } else { flow.selection.leftOutPlaylists.insert(songs.id) }
                                }
                            ),
                            identifier: "importKind-librarySongs"
                        )
                    }
                }
                if !library.albums.isEmpty {
                    SettingsSection(title: "ALBUMS") {
                        kindSwitch(.albums, title: "Albums", subtitle: "\(SettingsFormat.count(library.albums.count, "album")), added to your favorites")
                        if flow.selection.kinds.contains(.albums) {
                            SettingsRule()
                            pickRow("Choose Albums", chosen: library.albums.count - flow.selection.leftOutAlbums.count, of: library.albums.count) {
                                ImportPickPage(title: "Albums", rows: library.albums.enumerated().map { ("\($0.offset)", $0.element.title, $0.element.artist) }, leftOut: albumsLeftOut)
                            }
                        }
                    }
                }
                if !library.artists.isEmpty {
                    SettingsSection(title: "ARTISTS") {
                        kindSwitch(.artists, title: "Artists", subtitle: "\(SettingsFormat.count(library.artists.count, "artist")), added to your favorites")
                        if flow.selection.kinds.contains(.artists) {
                            SettingsRule()
                            pickRow("Choose Artists", chosen: library.artists.count - flow.selection.leftOutArtists.count, of: library.artists.count) {
                                ImportPickPage(title: "Artists", rows: library.artists.enumerated().map { ("\($0.offset)", $0.element.name, nil) }, leftOut: artistsLeftOut)
                            }
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            ImportBottomBar(
                title: "Find on Your Server",
                isEnabled: isOnline && !flow.selection.isEmpty(in: library),
                note: isOnline ? nil : "Connect to your server to import.",
                identifier: "importFind",
                action: onMatch
            )
        }
    }

    private func kindSwitch(_ kind: ImportKind, title: String, subtitle: String) -> some View {
        SettingsSwitchRow(
            title: title,
            subtitle: subtitle,
            isOn: Binding(
                get: { flow.selection.kinds.contains(kind) },
                set: { on in
                    if on { flow.selection.kinds.insert(kind) } else { flow.selection.kinds.remove(kind) }
                }
            ),
            identifier: "importKind-\(kind.rawValue)"
        )
    }

    private func pickRow<Page: View>(_ title: String, chosen: Int, of total: Int, @ViewBuilder page: @escaping () -> Page) -> some View {
        pickRow(title, subtitle: chosen == total ? "All \(total) in" : "\(chosen) of \(total) in", page: page)
    }

    private func pickRow<Page: View>(_ title: String, subtitle: String, @ViewBuilder page: @escaping () -> Page) -> some View {
        NavigationLink {
            page()
        } label: {
            HStack(spacing: 16) {
                SettingsLabels(title: title, subtitle: subtitle)
                ImportChevron()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(SettingsRowButtonStyle())
        .foregroundStyle(.primary)
    }

    /// The playlists that can be made or added to favourites: all but Apple Music's library songs.
    private var markable: [ImportedPlaylist] {
        library.playlists.filter { $0.role != .librarySongs }
    }

    private var libraryPlaylist: ImportedPlaylist? {
        library.playlists.first { $0.role == .librarySongs }
    }

    /// The liked songs and the playlists added to favourites, each song once.
    private var likedCount: Int {
        let marked = library.playlists.filter { flow.selection.favouritePlaylists.contains($0.id) }.flatMap(\.songs)
        return MatchWork(songs: library.savedSongs + marked).songs.count
    }

    /// "None", "“Favorite Songs”", "“Liked Songs” and “Gym”", "3 playlists".
    private var favouritesSubtitle: String {
        let names = markable.filter { flow.selection.favouritePlaylists.contains($0.id) }.map { "\u{201C}\($0.name)\u{201D}" }
        switch names.count {
        case 0: return "None"
        case 1, 2: return ImportWords.join(names)
        default: return SettingsFormat.count(names.count, "playlist")
        }
    }

    /// The pick page's "in" is a playlist added to favourites: what it leaves out are the others.
    private var notFavourites: Binding<Set<String>> {
        let ids = markable.map(\.id)
        return Binding(
            get: { Set(ids).subtracting(flow.selection.favouritePlaylists) },
            set: { out in
                for id in ids { flow.selection.setFavourites(id, !out.contains(id)) }
            }
        )
    }

    /// The albums left out, by their place in the list.
    private var albumsLeftOut: Binding<Set<String>> {
        let albums = library.albums
        return Binding(
            get: { Set(albums.enumerated().filter { flow.selection.leftOutAlbums.contains($0.element) }.map { "\($0.offset)" }) },
            set: { ids in flow.selection.leftOutAlbums = Set(ids.compactMap(Int.init).filter(albums.indices.contains).map { albums[$0] }) }
        )
    }

    private var artistsLeftOut: Binding<Set<String>> {
        let artists = library.artists
        return Binding(
            get: { Set(artists.enumerated().filter { flow.selection.leftOutArtists.contains($0.element) }.map { "\($0.offset)" }) },
            set: { ids in flow.selection.leftOutArtists = Set(ids.compactMap(Int.init).filter(artists.indices.contains).map { artists[$0] }) }
        )
    }
}

/// Each playlist, album or artist in or out.
private struct ImportPickPage: View {
    let title: String
    var note: String?
    let rows: [(id: String, title: String, subtitle: String?)]
    @Binding var leftOut: Set<String>

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let note {
                    Text(note).importNote()
                }
                HStack(spacing: 12) {
                    Button("All In") { leftOut = [] }
                        .accessibilityIdentifier("importPickAllIn")
                    Button("All Out") { leftOut = Set(rows.map(\.id)) }
                        .accessibilityIdentifier("importPickAllOut")
                    Spacer()
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                LazyVStack(spacing: 0) {
                    ForEach(rows, id: \.id) { row in
                        if row.id != rows.first?.id { SettingsRule(indent: 16) }
                        SettingsSwitchRow(
                            title: row.title,
                            subtitle: row.subtitle,
                            isOn: Binding(
                                get: { !leftOut.contains(row.id) },
                                set: { on in if on { leftOut.remove(row.id) } else { leftOut.insert(row.id) } }
                            )
                        )
                    }
                }
                .background(Palette.surface)
                .clipShape(.rect(cornerRadius: 12))
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 8)
        }
        .background(Palette.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Progress

/// The matching's and the writes' progress line.
private struct ImportProgressStep: View {
    let flow: ImportFlowModel
    let isWriting: Bool

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if flow.progress.total > 0 {
                ProgressView(value: Double(flow.progress.done), total: Double(flow.progress.total))
                    .padding(.horizontal, 48)
            } else {
                ProgressView()
            }
            Text(line)
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .padding(.horizontal, 32)
                .accessibilityIdentifier("importProgress")
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var line: String {
        if isWriting {
            return flow.progress.total > 0 ? "Writing to your server… \(flow.progress.done) of \(flow.progress.total)" : "Writing to your server…"
        }
        if flow.isReadingLibrary { return "Reading your server's library…" }
        return flow.progress.total > 0
            ? "Asking your server about the rest… \(flow.progress.done) of \(flow.progress.total)"
            : "Finding your music on your server…"
    }
}

// MARK: - Close matches

/// Each close match, to accept or refuse; one by one or all together.
private struct ImportCloseStep: View {
    @Bindable var flow: ImportFlowModel

    var body: some View {
        let items = flow.review?.closeItems ?? []
        ScrollView {
            VStack(spacing: 16) {
                Text(items.count == 1
                     ? "This is on your server in another form. Accept it, or refuse it and it counts as missing."
                     : "These \(items.count) are on your server in another form. Accept them, or refuse them and they count as missing.")
                    .importNote()
                HStack(spacing: 12) {
                    Button("Accept All") { flow.review?.answerAll(true) }
                        .accessibilityIdentifier("importAcceptAll")
                    Button("Refuse All") { flow.review?.answerAll(false) }
                        .accessibilityIdentifier("importRefuseAll")
                    Spacer()
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                LazyVStack(spacing: 10) {
                    ForEach(items, id: \.self) { item in
                        ImportCloseRow(item: item, review: flow.review, answer: answerBinding(item))
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom) {
            let left = flow.review?.unansweredCloseCount ?? 0
            ImportBottomBar(
                title: "Continue",
                isEnabled: left == 0,
                note: left == 0 ? nil : (left == 1 ? "1 left to answer" : "\(left) left to answer"),
                identifier: "importCloseContinue",
                action: flow.closeMatchesDone
            )
        }
    }

    private func answerBinding(_ item: CloseItem) -> Binding<Bool?> {
        Binding(
            get: { flow.review?.closeAnswers[item] },
            set: { flow.review?.closeAnswers[item] = $0 }
        )
    }
}

private struct ImportCloseRow: View {
    let item: CloseItem
    let review: ImportReview?
    @Binding var answer: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(source.title)
                    .font(.system(size: 16))
                Text(source.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryText)
                Text("On your server: \(server)")
                    .font(.system(size: 13))
                    .padding(.top, 4)
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                choiceButton("Accept", systemImage: "checkmark", isOn: answer == true) { answer = true }
                choiceButton("Refuse", systemImage: "xmark", isOn: answer == false) { answer = false }
            }
        }
        .padding(14)
        .background(Palette.surface)
        .clipShape(.rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }

    private func choiceButton(_ title: String, systemImage: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(isOn ? Palette.accent : Color.secondary)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var source: (title: String, subtitle: String) {
        switch item {
        case .song(let song): (song.title, [song.artist, song.album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        case .album(let album): (album.title, "Album · \(album.artist)")
        case .artist(let artist): (artist.name, "Artist")
        }
    }

    private var server: String {
        switch item {
        case .song(let song):
            guard let found = review?.report.songs[song]?.found else { return "" }
            return [found.title, found.artists.first, found.album].compactMap { $0 }.joined(separator: " · ")
        case .album(let album):
            guard let found = review?.report.albums[album]?.found else { return "" }
            return [found.title, found.artists.first].compactMap { $0 }.joined(separator: " · ")
        case .artist(let artist):
            return review?.report.artists[artist]?.found?.name ?? ""
        }
    }

    private var reason: String {
        switch item {
        case .song(let song): review?.report.songs[song]?.reason.shownText ?? ""
        case .album(let album): review?.report.albums[album]?.reason.shownText ?? ""
        case .artist(let artist): review?.report.artists[artist]?.reason.shownText ?? ""
        }
    }
}

// MARK: - The Missing step

/// The totals, each part with missing music and its choice (none until made), and the one confirm.
private struct ImportMissingStep: View {
    @Bindable var flow: ImportFlowModel
    let onConfirm: () -> Void

    @State private var expanded: Set<ImportGroup> = []

    var body: some View {
        let needing = flow.needingChoice
        ScrollView {
            VStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(totals, id: \.self) { line in
                        Text(line)
                            .font(.system(size: 15))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let unchecked = flow.review?.report.unchecked, unchecked > 0 {
                        Text(unchecked == 1
                             ? "1 couldn't be checked with your server and counts as missing. Check Again finds it later."
                             : "\(unchecked) couldn't be checked with your server and count as missing. Check Again finds them later.")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .padding(.horizontal, 16)
                .accessibilityIdentifier("importTotals")

                if !needing.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsSection(title: "WHAT IS MISSING") {
                            HStack(spacing: 16) {
                                SettingsLabels(title: needing.count == 1 ? "Choose below" : "Choose for All", subtitle: nil)
                                if needing.count > 1 {
                                    choiceMenu(current: commonChoice, identifier: "importChooseAll", waitAdds: flow.review?.waitPlaylistsNote) { flow.chooseForAll($0) }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                        Text("Import Now makes it with what is on your server and remembers the rest on your Missing Music list. Wait makes nothing until all of it is there. Leave Out brings none of it and forgets it.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 32)
                    }
                }

                ForEach(flow.parts.filter(\.hasMissing)) { part in
                    partSection(part)
                }

                let complete = flow.parts.filter { !$0.hasMissing }
                if !complete.isEmpty {
                    SettingsSection(title: "ALL THERE") {
                        ForEach(complete) { part in
                            if part.id != complete.first?.id { SettingsRule(indent: 16) }
                            SettingsRow(title: part.title, subtitle: countLine(part)) { EmptyView() }
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            ImportBottomBar(
                // Until every choice is made the numbers would leave those parts out: just "Import".
                title: flow.needingChoice.contains { flow.choices[$0] == nil } ? "Import" : flow.plan?.confirmTitle ?? "Import",
                isEnabled: flow.isReady,
                note: flow.isReady ? flow.plan?.waitNote ?? "Nothing on your server is deleted." : notReadyNote,
                identifier: "importConfirm",
                action: onConfirm
            )
        }
    }

    private var notReadyNote: String {
        let left = flow.needingChoice.filter { flow.choices[$0] == nil }.count
        if left == 0 { return "Nothing is chosen to import." }
        return left == 1 ? "Choose what happens to 1 part with missing music." : "Choose what happens to \(left) parts with missing music."
    }

    /// "412 of 480 songs are on your server; 68 are missing."
    private var totals: [String] {
        var lines: [String] = []
        let songs = flow.songTotals
        if songs.total > 0 {
            lines.append(songs.found == songs.total
                         ? (songs.total == 1 ? "The song is on your server." : "All \(songs.total) songs are on your server.")
                         : "\(songs.found) of \(SettingsFormat.songs(songs.total).lowercased()) are on your server; \(songs.total - songs.found) \(songs.total - songs.found == 1 ? "is" : "are") missing.")
        }
        for (id, noun) in [(ImportGroup.albums, "album"), (.artists, "artist")] {
            guard let part = flow.parts.first(where: { $0.id == id }) else { continue }
            lines.append(part.found == part.total
                         ? "All \(SettingsFormat.count(part.total, noun)) are on your server."
                         : "\(part.found) of \(SettingsFormat.count(part.total, noun)) are on your server; \(part.total - part.found) \(part.total - part.found == 1 ? "is" : "are") missing.")
        }
        return lines
    }

    private func countLine(_ part: ImportReview.Part) -> String {
        let noun = part.id == .albums ? "album" : part.id == .artists ? "artist" : "song"
        return "\(part.found) of \(SettingsFormat.count(part.total, noun)) on your server"
    }

    private var commonChoice: MissingChoice? {
        let chosen = Set(flow.needingChoice.map { flow.choices[$0] })
        return chosen.count == 1 ? chosen.first ?? nil : nil
    }

    private func partSection(_ part: ImportReview.Part) -> some View {
        SettingsSection(title: part.title.uppercased()) {
            HStack(spacing: 16) {
                SettingsLabels(title: countLine(part), subtitle: "\(part.missing.count) missing")
                choiceMenu(current: flow.choices[part.id], identifier: "importChoice-\(part.title)") { flow.choices[part.id] = $0 }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            let shown = expanded.contains(part.id) ? part.missing : Array(part.missing.prefix(5))
            ForEach(shown) { entry in
                SettingsRule(indent: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.system(size: 15))
                    let detail = [entry.artist, entry.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    if let reason = part.reasons[entry.id] {
                        Text(reason.shownText)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            if part.missing.count > 5 {
                SettingsRule(indent: 16)
                Button(expanded.contains(part.id) ? "Show Fewer" : "Show All \(part.missing.count)") {
                    if expanded.contains(part.id) { expanded.remove(part.id) } else { expanded.insert(part.id) }
                }
                .font(.system(size: 15))
                .foregroundStyle(Palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    /// `waitAdds`: what Wait costs, added to its explanation ("Choose for All": the playlists not made now).
    private func choiceMenu(current: MissingChoice?, identifier: String, waitAdds: String? = nil, choose: @escaping (MissingChoice) -> Void) -> some View {
        Menu {
            ForEach(MissingChoice.allCases, id: \.self) { choice in
                Button {
                    choose(choice)
                } label: {
                    Text(choice.title)
                    Text(choice == .wait && waitAdds != nil ? "\(choice.explanation); \(waitAdds ?? "")" : choice.explanation)
                    if current == choice { Image(systemName: "checkmark") }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current?.shortTitle ?? "Choose")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .font(.system(size: 16, weight: current == nil ? .semibold : .regular))
            .foregroundStyle(Palette.accent)
            .lineLimit(1)
        }
        .fixedSize()
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Done

/// What was made, what failed and why.
private struct ImportDoneStep: View {
    let flow: ImportFlowModel
    let onDone: () -> Void

    var body: some View {
        let outcome = flow.outcome ?? ImportOutcome()
        let heading = flow.doneHeading ?? ImportDoneHeading(outcome: outcome, remembered: [])
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 10) {
                    Image(systemName: mark(heading.mark))
                        .font(.system(size: 48))
                        .foregroundStyle(heading.mark == .allIn ? Palette.green : Palette.orange)
                    Text(heading.title)
                        .font(.system(size: 20, weight: .semibold))
                        .accessibilityIdentifier("importDoneTitle")
                    if let line = heading.line {
                        Text(line)
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }
                .padding(.top, 16)
                let lines = ImportOutcomeLines.lines(outcome, remembered: flow.rememberedCount)
                if !lines.isEmpty {
                    SettingsSection(title: "IMPORTED") {
                        ForEach(lines, id: \.self) { line in
                            if line != lines.first { SettingsRule(indent: 16) }
                            SettingsRow(title: line) { EmptyView() }
                        }
                    }
                }
                if !outcome.failures.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsSection(title: "COULDN'T BE WRITTEN") {
                            ForEach(Array(outcome.failures.enumerated()), id: \.offset) { item in
                                if item.offset > 0 { SettingsRule(indent: 16) }
                                SettingsRow(title: item.element.part, subtitle: item.element.message) { EmptyView() }
                            }
                        }
                        Text("They're kept on your Missing Music list as found. Check Again there writes them.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 32)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .safeAreaInset(edge: .bottom) {
            ImportBottomBar(title: "Done", isEnabled: true, note: nil, identifier: "importDone", action: onDone)
        }
    }

    /// A check when it's in, an exclamation when something failed, a clock when it all waits.
    private func mark(_ mark: ImportDoneHeading.Mark) -> String {
        switch mark {
        case .allIn: "checkmark.circle.fill"
        case .mostIn: "exclamationmark.circle.fill"
        case .nothingMade: "clock.circle.fill"
        }
    }
}

/// The outcome's lines, shared with Check Again's toast.
enum ImportOutcomeLines {
    static func lines(_ outcome: ImportOutcome, remembered: Int = 0) -> [String] {
        var lines: [String] = []
        for made in outcome.madePlaylists {
            lines.append("Made \u{201C}\(made.name)\u{201D} with \(SettingsFormat.songs(made.songCount).lowercased())")
        }
        if outcome.addedSongs > 0 { lines.append("Added \(SettingsFormat.songs(outcome.addedSongs).lowercased()) to playlists") }
        if outcome.favouritedSongs > 0 { lines.append("Added \(SettingsFormat.songs(outcome.favouritedSongs).lowercased()) to favorites") }
        if outcome.favouritedAlbums > 0 { lines.append("Added \(SettingsFormat.count(outcome.favouritedAlbums, "album")) to favorites") }
        if outcome.favouritedArtists > 0 { lines.append("Added \(SettingsFormat.count(outcome.favouritedArtists, "artist")) to favorites") }
        if remembered > 0 { lines.append("Remembered \(remembered) missing on your Missing Music list") }
        return lines
    }
}

// MARK: - Pieces

/// The step's one button at the bottom, full width, with a line under it.
struct ImportBottomBar: View {
    let title: String
    let isEnabled: Bool
    let note: String?
    let identifier: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accent)
            .disabled(!isEnabled)
            .accessibilityIdentifier(identifier)
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Palette.background)
    }
}

extension View {
    /// A step's explaining text, as the import page's.
    func importNote() -> some View {
        font(.system(size: 15))
            .foregroundStyle(Palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
    }
}

extension SettingsFormat {
    /// "1 album", "12 albums".
    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }
}

extension MissingChoice {
    var title: String {
        switch self {
        case .importNow: "Import Now, Remember the Rest"
        case .wait: "Wait"
        case .leaveOut: "Leave Out"
        }
    }

    var shortTitle: String {
        switch self {
        case .importNow: "Import Now"
        case .wait: "Wait"
        case .leaveOut: "Leave Out"
        }
    }

    var explanation: String {
        switch self {
        case .importNow: "With what is on your server; the rest is remembered"
        case .wait: "Not made until all of it is there"
        case .leaveOut: "Not imported, not remembered"
        }
    }
}

extension MatchReason {
    /// The reason in the app's words.
    var shownText: String {
        switch self {
        case .sameSong: "The same song"
        case .sameAlbum: "The same album"
        case .sameName: "The same artist"
        case .otherVersion(let mark): "Another version (\(mark.shownName))"
        case .otherAlbum(let album): album.isEmpty ? "On another album" : "On another album: \(album)"
        case .otherLength(let seconds): "A different length (\(seconds) seconds apart)"
        case .noArtistGiven: "No artist was given; only the title matches"
        case .partOfName: "Only part of the name matches"
        case .similarTitle: "A similar title"
        case .artistNotOnServer: "The artist isn't on your server"
        case .notOnServer: "Not on your server"
        case .notChecked: "Couldn't be checked with your server"
        case .refused: "You refused the close match"
        }
    }
}

extension VersionMark {
    var shownName: String {
        switch self {
        case .live: "live"
        case .acoustic: "acoustic"
        case .demo: "demo"
        case .remix: "remix"
        case .instrumental: "instrumental"
        case .edit: "edit"
        case .mono: "mono"
        case .remaster: "remaster"
        case .edition: "another edition"
        }
    }
}

// MARK: - The entry

/// What the flow starts from: one reading's library (the ways in give it).
struct ImportFlowItem: Identifiable {
    let id = UUID()
    let library: ImportedLibrary
    /// Called after Done, once the import has written (the result page goes back to the import's page).
    var onFinished: (() -> Void)?
}

extension View {
    /// Shows the import's flow for a reading, in a sheet over the page.
    func importFlow(_ item: Binding<ImportFlowItem?>) -> some View {
        sheet(item: item) { item in
            ImportFlowView(library: item.library, onFinished: item.onFinished)
        }
    }
}
