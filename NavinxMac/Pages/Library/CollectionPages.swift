import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Listening History (the iPhone's `SongCollectionView`, Home's clock button): the played songs, latest first,
/// with Play All, Shuffle and the count; it follows the library as the sync fills it. Cmd-R loads again (the
/// iPhone's pull).
struct HistoryPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(RecommendationModel.self) private var recommendations
    @Environment(PlayerModel.self) private var player
    @State private var songs: [Song]?
    @State private var isReady = false
    @State private var selection: Set<SongListID> = []

    private struct Inputs: Equatable {
        let songCount: Int
        let lastSynced: Date?
    }

    private var inputs: Inputs { Inputs(songCount: library.allSongs.count, lastSynced: library.lastSynced) }

    private var isFillingUp: Bool { library.isSyncingQuietly && library.lastSynced == nil }

    private var emptyPage: SongCollectionLogic.EmptyPage {
        SongCollectionLogic.emptyPage(
            hasPlays: SongCollectionLogic.hasPlays(recommendations.data.profiles),
            libraryReady: isReady && !isFillingUp
        )
    }

    var body: some View {
        // A stack, not a Group: a Group gives its modifiers to each child, so the load ran again when the page came.
        ZStack {
            if let songs, !songs.isEmpty {
                List(selection: $selection) {
                    VStack(alignment: .leading, spacing: 0) {
                        PageHeading("Listening History")
                        actionRow(songs)
                        if isFillingUp {
                            Text("Still loading your library...")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.secondaryText)
                                .padding(.horizontal, 24)
                                .padding(.bottom, 8)
                        }
                    }
                    .songListHeaderRow()
                    SongListColumnTitles(columns: .mixed)
                        .songListHeaderRow()
                        .padding(.horizontal, 8)
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        SongListRow(song: song, columns: .mixed).tag(SongListID.song(index))
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .songListActions(songs: songs, selection: $selection)
            } else if songs != nil, let text = emptyPage.text {
                DetailMessage(icon: "music.note", text: text)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .pageBackground()
        .navigationTitle("Listening History")
        .background { RefreshKey { Task { await load() } } }
        .task {
            if !isReady { await load() }
        }
        .task(id: inputs) { await refill() }
    }

    private func actionRow(_ songs: [Song]) -> some View {
        HStack(spacing: 12) {
            Button { player.playInOrder(songs) } label: {
                Label("Play All", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.vertical, 3)
            }
            // The iPhone's solid Play All and plain Shuffle, readable in every accent (M9).
            .buttonStyle(NeutralGlassButtonStyle(prominent: true))
            Button { player.playShuffled(songs) } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(.system(size: 13, weight: .medium))
                    .padding(.vertical, 3)
            }
            .buttonStyle(NeutralGlassButtonStyle())
            Spacer(minLength: 0)
            Text("\(CountText.songs(songs.count)) • \(SongCollectionLogic.durationSummary(songs))")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .padding(.bottom, 12)
    }

    private func load() async {
        await library.loadLibraryIfNeeded()
        isReady = true
        await refill()
    }

    private func refill() async {
        let found = await SongCollectionLogic.historyInBackground(profiles: recommendations.data.profiles, allSongs: library.allSongs)
        if !Task.isCancelled {
            songs = found
            pageNote("history songs=\(found.count)")
        }
    }
}

/// New Releases (the iPhone's `AlbumCollectionView`, New's "See All"): the server's 60 newest albums in a grid
/// that fills the window, with the A–Z index; offline it says it needs the server. Cmd-R loads again.
struct NewReleasesPage: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @State private var albums: [Album]?
    @State private var failed = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                PageHeading("New Releases")
                content
            }
            .overlay(alignment: .trailing) {
                if let albums, albums.count >= AlbumIndex.minimumAlbums {
                    AlbumIndexBar(albums: albums, proxy: proxy)
                        .padding(.trailing, 4)
                }
            }
        }
        .pageBackground()
        .navigationTitle("New Releases")
        .background { RefreshKey { Task { await load() } } }
        .task {
            if albums == nil { await load() }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let albums {
            if albums.isEmpty {
                DetailMessage(icon: "opticaldisc", text: "No albums found").padding(.top, 80)
            } else {
                AlbumGrid(albums: albums)
            }
        } else if failed, account.isOffline {
            DetailMessage(icon: "wifi.slash", text: "New Releases need your server").padding(.top, 80)
        } else if failed {
            DetailMessage(icon: "exclamationmark.circle", text: "Error loading albums") {
                Task { await load() }
            }
            .padding(.top, 80)
        } else {
            ProgressView().padding(.top, 120)
        }
    }

    private func load() async {
        failed = false
        do {
            guard let client = account.client else { throw SubsonicError.network }
            albums = try await client.albumList(.newest, size: 60)
            pageNote("new releases albums=\(albums?.count ?? 0)")
        } catch is CancellationError {
        } catch {
            failed = true
            if albums != nil, !account.isOffline { toasts.show("Error loading albums") }
        }
    }
}

/// The A–Z index at the side of an album grid (the iPhone's): a letter scrolls to the first album under it.
struct AlbumIndexBar: View {
    let albums: [Album]
    let proxy: ScrollViewProxy

    var body: some View {
        ViewThatFits(in: .vertical) {
            letters
            ScrollView(showsIndicators: false) { letters }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .appGlass(in: .rect(cornerRadius: 14))
        .padding(.vertical, 8)
    }

    private var letters: some View {
        VStack(spacing: 0) {
            ForEach(AlbumIndex.letters, id: \.self) { letter in
                Button {
                    guard let album = AlbumIndex.firstAlbum(letter, in: albums) else { return }
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(album.id, anchor: .top) }
                } label: {
                    Text(letter)
                        .font(.system(size: 9.5, weight: .bold))
                        .frame(height: 15)
                        .padding(.horizontal, 4)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Cmd-R on a page: the iPhone's pull to refresh.
struct RefreshKey: View {
    let action: () -> Void

    var body: some View {
        Button("Refresh", action: action)
            .keyboardShortcut("r", modifiers: .command)
            .hidden()
    }
}
