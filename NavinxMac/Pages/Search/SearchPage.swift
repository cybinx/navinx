import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Search (the iPhone's `SearchView`), driven by the window toolbar's field: the guesses from the Mac's library
/// on every keystroke (N74, D300), the server's finds under them, "Did you mean …?" (C106), the filter chips, the
/// sections, Recent Searches, Scan Library for administrators, the server's own section (C27) and the downloads'
/// search offline. A song plays (a station online) on a double-click; right-click is the song menu.
struct SearchPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountModel.self) private var account
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(HubModel.self) private var hub
    @Environment(ToastCenter.self) private var toasts
    @Environment(AppNavigator.self) private var navigator

    @Environment(\.openLibraryRoute) private var openRoute
    /// The toolbar's search field.
    @Binding var text: String
    /// Return in the field: counted by the window, as the field is the toolbar's (`MainWindow`).
    var submits = 0
    /// What's on screen: the guesses from the phone's library with the server's finds under them.
    @State private var result: SearchResult?
    /// The words `result` was found for; the field may have moved on while the next search waits.
    @State private var resultQuery = ""
    /// The server's own finds (with the close spellings), and the words they were for.
    @State private var serverResult: SearchResult?
    @State private var serverQuery = ""
    /// The library on the phone, ready to guess from (N74, D300); nil until built and offline.
    @State private var predictor: PredictiveIndex?
    /// The guesses for `predictionQuery`, made on every keystroke.
    @State private var prediction: PredictiveIndex.Prediction?
    @State private var predictionQuery = ""
    /// The best guess, shown as the top result under All.
    @State private var guess: SearchSections.TopResult?
    /// `result` came from the downloads, with no server.
    @State private var resultWasOffline = false
    /// The artist offered as "Did you mean …?" when nothing matched exactly (C106, D283).
    @State private var suggestion: Artist?
    @State private var isSearching = false
    /// The words whose search failed: the page says so, with a Retry, until the words change.
    @State private var failedQuery: String?
    @State private var filter: SearchFilter = .all
    @State private var recents = RecentSearches()
    /// Navidrome only lets an administrator scan, so the button is theirs alone (C30, D122).
    @State private var isAdmin = false
    @State private var isScanning = false

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasResults: Bool { result != nil && !trimmedQuery.isEmpty }

    /// The field's words, under the iPhone's name.
    private var query: String {
        get { text }
        nonmutating set { text = newValue }
    }

    var body: some View {
        ScrollView {
            PageHeading("Search")
            if hasResults { filterChips }
            if isSearching {
                ProgressView()
                    .controlSize(.large)
                    .padding(.vertical, 48)
                    .frame(maxWidth: .infinity)
            } else if let failedQuery, failedQuery == trimmedQuery {
                DetailMessage(icon: "exclamationmark.circle", text: "Error searching") {
                    Task { await performSearch(failedQuery) }
                }
                .padding(.top, 80)
            } else if let result, hasResults {
                results(result)
            } else {
                idle
            }
        }
        .pageBackground()
        .navigationTitle("Search")
        // Words are kept for "Recent Searches" when they are submitted or a result is opened.
        .onChange(of: submits) {
            recents.add(trimmedQuery)
            if let failedQuery, failedQuery == trimmedQuery { Task { await performSearch(failedQuery) } }
        }
        .task(id: SearchKey(query: trimmedQuery, hasServer: account.client != nil)) { await searchAfterPause() }
        .task(id: PredictionInputs(
            account: account.active?.id, artists: library.artists.count, albums: library.allAlbums.count,
            songs: library.allSongs.count, synced: library.lastSynced
        )) {
            let index = await SearchPrediction.index(artists: library.artists, albums: library.allAlbums, songs: library.allSongs)
            guard !Task.isCancelled else { return }
            predictor = index
            if !trimmedQuery.isEmpty { await predict(trimmedQuery) }
        }
        // A link's text (C39): searched as if typed, and kept as a recent search.
        .onChange(of: navigator.searchText, initial: true) {
            guard let text = navigator.searchText else { return }
            navigator.searchText = nil
            query = text
            recents.add(text)
        }
        .task(id: account.active) {
            isAdmin = await account.isAdmin()
            pageNote("search idle: recent searches \(recents.queries.count), admin \(isAdmin)")
        }
        .task(id: HubSearchKey(query: trimmedQuery, isShown: hub.isShown)) { await hub.searchAfterPause(trimmedQuery) }
    }

    // MARK: Searching

    /// Flutter `_onSearchChanged`: 250 ms after the last keystroke. Typing on cancels this one.
    private func searchAfterPause() async {
        let query = trimmedQuery
        guard !query.isEmpty else {
            result = nil
            serverResult = nil
            prediction = nil
            guess = nil
            suggestion = nil
            failedQuery = nil
            isSearching = false
            return
        }
        // Coming back to the tab: the results on screen are already these words' (from the server,
        // or from the downloads when offline), so they stay without a new search.
        if result != nil, serverQuery == query, resultQuery == query, resultWasOffline == (account.client == nil) {
            isSearching = false
            return
        }
        await predict(query)
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        await performSearch(query)
    }

    /// The guesses for `query` from the library on the phone, on every keystroke (N74, D300). With
    /// none, what's on screen stays until the server answers, so "No results" doesn't flash between letters.
    private func predict(_ query: String) async {
        guard account.client != nil, let predictor else {
            prediction = nil
            return
        }
        let found = await SearchPrediction.predict(query, in: predictor)
        guard !Task.isCancelled, query == trimmedQuery else { return }
        prediction = found
        predictionQuery = query
        guard !found.isEmpty else { return }
        compose(for: query)
        isSearching = false
    }

    /// The guesses for `query`, when they are for these words.
    private func predicted(for query: String) -> PredictiveIndex.Prediction? {
        predictionQuery == query ? prediction : nil
    }

    /// One search for `query`; also the Retry. A search the field has moved on from is dropped.
    private func performSearch(_ query: String) async {
        failedQuery = nil
        guard let client = account.client else {
            // Offline: the downloaded songs (Flutter `_searchLocal`; Flutter's offline search failed silently).
            result = SearchResult(songs: OfflineLogic.search(downloads.offlineSongs, query: query))
            pageNote("search offline: songs \(result?.songs.count ?? 0)")
            serverResult = result
            serverQuery = query
            guess = nil
            suggestion = nil
            resultQuery = query
            resultWasOffline = true
            isSearching = false
            return
        }
        // With guesses on screen the server's finds join them quietly; without, the spinner shows.
        let guesses = predicted(for: query)
        if guesses?.isEmpty ?? true { isSearching = true }
        do {
            let found = try await client.search(query)
            guard !Task.isCancelled, query == trimmedQuery else { return }
            // With nothing found, the spinner stays for the close spellings rather than flashing "No results".
            let nothingExact = found.isEmpty && !SearchPrediction.hasExactGuess(guesses)
                && !library.playlists.contains { $0.name.lowercased().contains(query.lowercased()) }
            if !nothingExact { show(found, for: query) }
            let close = await closeMatches(for: query, exact: found, client: client)
            guard !Task.isCancelled, query == trimmedQuery else { return }
            if let close {
                show(close.result, for: query)
                suggestion = nothingExact ? close.best : nil
                pageNote("search close spellings: did you mean \(suggestion != nil), artists \(close.result.artists.count)")
            } else if nothingExact {
                show(found, for: query)
            }
        } catch {
            guard !Task.isCancelled, query == trimmedQuery else { return }
            isSearching = false
            // The guesses stay when there are some.
            if let guesses, !guesses.isEmpty { return }
            // Flutter shows no error here, but then the old results or the empty page stay under the words.
            result = nil
            failedQuery = query
        }
    }

    /// The server's finds for `query`, under the guesses.
    private func show(_ found: SearchResult, for query: String) {
        serverResult = found
        serverQuery = query
        suggestion = nil
        compose(for: query)
        isSearching = false
    }

    /// What's on screen for `query`: the guesses in their order, then what only the server found, so
    /// the server's answer adds rows under the guesses instead of reordering them.
    private func compose(for query: String) {
        let guesses = predicted(for: query)
        result = SearchPrediction.merging(serverQuery == query ? serverResult : nil, under: guesses)
        guess = guesses?.guess.map(SearchSections.TopResult.init)
        resultQuery = query
        resultWasOffline = false
        pageNote("search \(query.count) letters: songs \(result?.songs.count ?? 0), albums \(result?.albums.count ?? 0), artists \(result?.artists.count ?? 0), top result \(guess != nil), from the server \(serverQuery == query), did you mean \(suggestion != nil)")
    }

    /// Artists a letter or two off the words, from the full list kept on the phone (C106, D283), with
    /// the albums and songs of the closest one or two; nil when none is close or the server has them all.
    private func closeMatches(for query: String, exact: SearchResult, client: SubsonicClient) async -> (result: SearchResult, best: Artist)? {
        let artists = await library.loadedArtists()
        let matches = await Task.detached(priority: .userInitiated) {
            ArtistSpelling.closeMatches(for: query, in: artists)
        }.value
        let exactIDs = Set(exact.artists.map(\.id))
        let exactNames = Set(exact.artists.map { ArtistSpelling.foldedWords($0.name) })
        let close = matches.filter { !exactIDs.contains($0.artist.id) && !exactNames.contains(ArtistSpelling.foldedWords($0.artist.name)) }
        guard let best = close.first, !Task.isCancelled else { return nil }
        var albums: [Album] = []
        var songs: [Song] = []
        for artist in close.filter({ $0.edits == best.edits }).prefix(2).map(\.artist) {
            async let artistAlbums = try? client.artistAlbums(artistID: artist.id)
            async let named = try? client.search(artist.name, artistCount: 0, albumCount: 0, songCount: 20)
            albums += await artistAlbums ?? []
            songs += (await named)?.songs.filter { CloseMatches.isBy($0, artist) } ?? []
        }
        let result = CloseMatches.adding(artists: close.map(\.artist), albums: albums, songs: songs, to: exact)
        return (result, best.artist)
    }

    /// The words behind the results on screen go to "Recent Searches" when one of them is opened.
    private func saveRecent() {
        if hasResults { recents.add(resultQuery) }
    }

    private func open(_ route: LibraryRoute) {
        saveRecent()
        openRoute(route)
    }

    // MARK: Chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(SearchFilter.allCases, id: \.self) { chip in
                        chipButton(chip)
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .scrollClipDisabled()
        .frame(height: 44)
    }

    private func chipButton(_ chip: SearchFilter) -> some View {
        let button = Button { filter = chip } label: {
            Text(chip.title).font(.system(size: 13, weight: .semibold))
        }
        return button.filterChipStyle(selected: filter == chip)
    }

    // MARK: Nothing searched

    /// The recent searches, or with none a prompt (D210: "Browse all" and its tiles are gone).
    @ViewBuilder
    private var idle: some View {
        switch SearchIdleState(hasRecents: !recents.queries.isEmpty, searchesServer: account.client != nil) {
        case .recents:
            recentSearches
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .padding(.bottom, 48)
        case .prompt(let detail):
            SearchMessage(title: SearchIdleState.promptTitle, detail: detail)
                .padding(.horizontal, 16)
                .padding(.vertical, 64)
                .frame(maxWidth: .infinity)
        }
    }

    private var recentSearches: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent Searches").font(.system(size: 16, weight: .bold))
                Spacer()
                Button("Clear") { recents.clear() }
                    .font(.system(size: 13))
                    .foregroundStyle(.gray)
                    .buttonStyle(.plain)
            }
            FlowLayout(spacing: 8, runSpacing: 8) {
                ForEach(recents.queries, id: \.self) { recent in
                    HStack(spacing: 8) {
                        Button(recent) {
                            recents.add(recent)
                            runSearch(recent)
                        }
                            .font(.system(size: 14))
                            .buttonStyle(.plain)
                        Button("Remove \(recent)", systemImage: "xmark") { recents.remove(recent) }
                            .labelStyle(.iconOnly)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .appGlass(in: .capsule)
                }
            }
        }
        .padding(.bottom, 24)
    }

    /// A recent search: the query goes in the field, and the field's change searches.
    private func runSearch(_ text: String) {
        // The same word again wouldn't change the field, so nothing would end the spinner; after a
        // failed search it is the retry.
        guard text != trimmedQuery else {
            if let failedQuery, failedQuery == text { Task { await performSearch(text) } }
            return
        }
        isSearching = true
        query = text
    }

    // MARK: Scanning

    private var scanButton: some View {
        Button {
            Task { await scanThenSearch() }
        } label: {
            HStack(spacing: 8) {
                if isScanning { ProgressView() }
                Text(isScanning ? "Scanning..." : "Scan Library")
                    .font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 18)
            .frame(height: 40)
        }
        .buttonStyle(NeutralGlassButtonStyle(horizontalPadding: 0, verticalPadding: 0))
        .disabled(isScanning)
        .padding(.top, 16)
    }

    /// Scans the server's library, waits for it, then searches again for the same words.
    private func scanThenSearch() async {
        guard let client = account.client, !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let finished = try await client.scanAndWait()
            guard finished else {
                toasts.show("The scan is still running. Search again in a moment.")
                return
            }
            let found = try await client.search(trimmedQuery)
            show(found, for: trimmedQuery)
            failedQuery = nil
        } catch is CancellationError {
        } catch {
            toasts.show("Couldn't scan the library")
        }
    }

    // MARK: Results

    @ViewBuilder
    private func results(_ result: SearchResult) -> some View {
        let sections = SearchSections(result: result, playlists: library.playlists, query: query, filter: filter, guess: guess)
        if sections.showsNothing {
            VStack(spacing: 0) {
                SearchMessage(title: "No results found for \"\(resultQuery)\"", detail: "Please check your spelling or try another query.")
                // Only when nothing matched under any filter; a filter with no matches isn't a missing song.
                if isAdmin, !account.isOffline, sections.isEmpty { scanButton }
                HubSearchSection(top: 24)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 64)
            .frame(maxWidth: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let suggestion { didYouMean(suggestion) }
                if let top = sections.topResult {
                    sectionTitle("Top result").padding(.bottom, 12)
                    topCard(top, songs: sections.songs)
                        .frame(maxWidth: 480, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                }
                if !sections.songs.isEmpty {
                    sectionTitle("Songs").padding(.bottom, 10)
                    ForEach(sections.songs) { song in
                        SongListRow(song: song, columns: SongColumns(showsArtwork: true, showsArtist: true, showsAlbum: true))
                            .padding(.horizontal, 24)
                            .onTapGesture(count: 2) { play(song, among: sections.songs) }
                            .contextMenu { SongMenuItems(song: song) }
                    }
                    Color.clear.frame(height: 24)
                }
                if !sections.artists.isEmpty {
                    HorizontalSection(title: "Artists", horizontalPadding: 24, posterSide: 140) {
                        ForEach(sections.artists) { artist in
                            CoverCard(
                                title: artist.name,
                                subtitle: "Artist",
                                coverArt: artist.artworkReference,
                                size: 140,
                                isRound: true,
                                onTap: { open(.artist(artist)) }
                            )
                        }
                    }
                    .padding(.bottom, 24)
                }
                if !sections.albums.isEmpty {
                    HorizontalSection(title: "Albums", horizontalPadding: 24, posterSide: 150) {
                        ForEach(sections.albums) { album in
                            CoverCard(
                                title: album.name,
                                subtitle: album.artist,
                                coverArt: album.coverArt,
                                size: 150,
                                onTap: { open(.album(album)) }
                            )
                        }
                    }
                    .padding(.bottom, 24)
                }
                if !sections.playlists.isEmpty {
                    HorizontalSection(title: "Playlists", horizontalPadding: 24, posterSide: 150) {
                        ForEach(sections.playlists) { playlist in
                            // "Playlist • Musly" in Flutter (D35).
                            CoverCard(title: playlist.name, subtitle: "Playlist • Navinx", size: 150, onTap: { open(.playlist(playlist)) }) {
                                PlaylistArtwork(playlist: playlist, size: 120, cornerRadius: 4)
                            }
                        }
                    }
                }
                // Under every filter, as Flutter.
                HubSearchSection()
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .padding(.bottom, 48)
        }
    }

    /// "Did you mean …?": the artist's name goes in the field and is searched (C106, D283).
    private func didYouMean(_ artist: Artist) -> some View {
        Button {
            recents.add(artist.name)
            runSearch(artist.name)
        } label: {
            Text("Did you mean \(Text(artist.name).bold().foregroundStyle(Palette.accent))?")
                .font(.system(size: 15))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    /// Online, the song and radio after it (Flutter); offline there's no radio, so the found songs.
    private func play(_ song: Song, among songs: [Song]) {
        saveRecent()
        if account.isOffline {
            player.playSong(song, playlist: songs)
        } else {
            player.playAsStation(song)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .padding(.horizontal, 24)
    }

    @ViewBuilder
    private func topCard(_ top: SearchSections.TopResult, songs: [Song]) -> some View {
        switch top {
        case .artist(let artist):
            // Flutter's play button opens the artist too.
            BestMatchCard(
                title: artist.name,
                subtitle: "Artist",
                typeLabel: "Artist",
                coverArt: artist.artworkReference,
                isArtist: true,
                onTap: { open(.artist(artist)) },
                onPlay: { open(.artist(artist)) }
            )
        case .song(let song):
            BestMatchCard(
                title: song.title,
                subtitle: song.artist ?? "Unknown Artist",
                typeLabel: "Song",
                coverArt: song.coverArt,
                onTap: { play(song, among: songs) },
                onPlay: { play(song, among: songs) }
            )
        case .album(let album):
            BestMatchCard(
                title: album.name,
                subtitle: "Album • \(album.artist ?? "Unknown Artist")",
                typeLabel: "Album",
                coverArt: album.coverArt,
                onTap: { open(.album(album)) },
                onPlay: { open(.album(album)) }
            )
        }
    }
}

/// What the library search runs for: the words, and whether they go to the server or the downloads.
private struct SearchKey: Hashable {
    let query: String
    let hasServer: Bool
}

/// What the guesses' index is built from (N74, D300): a new account, list or sync builds it again.
private struct PredictionInputs: Hashable {
    let account: UUID?
    let artists: Int
    let albums: Int
    let songs: Int
    let synced: Date?
}

/// What the server's section is asked for: the words, and whether the server's tab is there.
private struct HubSearchKey: Hashable {
    let query: String
    let isShown: Bool
}

/// Search's own message under the magnifying glass: the prompt on an empty field, and "No results found".
private struct SearchMessage: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(.gray)
                .padding(.bottom, 12)
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
        }
    }
}

