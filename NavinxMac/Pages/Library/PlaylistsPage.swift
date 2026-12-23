import AppCore
import Combine
import ImportKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// All Playlists: the iPhone's Library tab (`LibraryView`, D210) on the Mac (Apple Music's "All Playlists"):
/// the missing songs' bar (C117), the sort menu, list or grid, Liked Songs, Downloaded Songs and the account's
/// playlists, and Create playlist. Settings is the Mac's own window (Cmd-,), so the iPhone's gear isn't here.
/// Cmd-R loads the library again (the iPhone's pull).
struct PlaylistsPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ToastCenter.self) private var toasts
    @Environment(AccountModel.self) private var account
    @Environment(PlayerModel.self) private var player
    @Environment(PlaylistSheets.self) private var playlistSheets
    @Environment(DownloadModel.self) private var downloads
    @Environment(WindowNavigation.self) private var navigation
    @Environment(\.serverMissing) private var serverMissing
    @Environment(\.openLibraryRoute) private var openRoute
    /// The playlists' sort, the iPhone's setting (D385); Recently played until one is chosen.
    @AppStorage(LibrarySort.storageKey) private var sort: LibrarySort = .recentlyPlayed
    /// This Mac's playlist plays for the account (`PlaylistPlays`), read each time the page shows (as the iPhone's
    /// Library), so the play disc doesn't move a playlist from under the pointer.
    @State private var plays: [String: Date] = [:]
    @State private var isGrid = false
    @State private var items: [LibraryEntry]?
    @State private var missing = MissingMusicModel()
    @State private var hidesMissingBar = false

    private struct Inputs: Equatable {
        let sort: LibrarySort
        let source: LibraryEntries.Source
    }

    private var inputs: Inputs {
        Inputs(sort: sort, source: .init(
            playlists: library.playlists, downloadedCount: downloads.downloadedIDs.count, plays: sort == .recentlyPlayed ? plays : [:]
        ))
    }

    var body: some View {
        ScrollView {
            PageHeading("Your Library")
            missingBar
            sortRow
            content
        }
        .pageBackground()
        .navigationTitle("All Playlists")
        .toolbar {
            ToolbarItem {
                Button("Create playlist", systemImage: "plus") { playlistSheets.isCreating = true }
                    .help("Create playlist")
            }
        }
        .background { RefreshKey { Task { await library.refresh() } } }
        .onAppear(perform: loadMissing)
        .task { await library.loadLibraryIfNeeded() }
        .onChange(of: account.active?.accountKey.mark) { loadMissing() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: DispatchQueue.main)) { _ in
            let hidden = MissingBarSetting.isHidden(profile: account.active?.id.uuidString)
            if hidden != hidesMissingBar { hidesMissingBar = hidden }
        }
        .task(id: inputs) {
            let inputs = inputs
            let built = await LibraryEntries.buildInBackground(sort: inputs.sort, source: inputs.source)
            if !Task.isCancelled {
                items = built
                pageNote("all playlists rows=\(built.count) sort=\(inputs.sort) missing bar=\(MissingBarSetting.text(missing.list) != nil && !hidesMissingBar)")
            }
        }
    }

    /// While songs from an import are missing (C117, D298): to the server's section where it offers one, else
    /// to Missing Music.
    @ViewBuilder
    private var missingBar: some View {
        if !hidesMissingBar, let text = MissingBarSetting.text(missing.list) {
            MissingSongsBar(text: text) {
                if let serverMissing {
                    serverMissing.open(nil)
                } else {
                    openRoute(.missingMusic)
                }
            } hide: {
                withAnimation { hidesMissingBar = true }
                MissingBarSetting.setHidden(true, profile: account.active?.id.uuidString)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 4)
        }
    }

    private func loadMissing() {
        missing.load(account: account.active?.accountKey.mark)
        hidesMissingBar = MissingBarSetting.isHidden(profile: account.active?.id.uuidString)
        // And the playlist plays (D385).
        let played = PlaylistPlays.dates(account: account.active?.accountKey.mark)
        if played != plays { plays = played }
    }

    private var sortRow: some View {
        HStack {
            Picker("Sort by", selection: $sort) {
                ForEach(LibrarySort.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
            Spacer()
            Picker("Layout", selection: $isGrid) {
                Label("Switch to List", systemImage: "list.bullet").tag(false)
                Label("Switch to Grid", systemImage: "square.grid.2x2").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if let items { rows(items) } else { ProgressView().padding(.vertical, 64) }
    }

    @ViewBuilder
    private func rows(_ items: [LibraryEntry]) -> some View {
        if isGrid {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 20)], alignment: .leading, spacing: 22) {
                ForEach(items) { item in
                    Button { open(item) } label: { gridCell(item) }
                        .buttonStyle(.plain)
                        .opacity(isGreyed(item) ? 0.4 : 1)
                        .modifier(PlaylistMenu(item: item))
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    Button { open(item) } label: { listRow(item) }
                        .buttonStyle(.plain)
                        .opacity(isGreyed(item) ? 0.4 : 1)
                        .modifier(PlaylistMenu(item: item))
                    Divider().padding(.leading, 70)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
        }
    }

    private func listRow(_ item: LibraryEntry) -> some View {
        HStack(spacing: 14) {
            listArtwork(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 14, weight: isPinned(item) ? .bold : .semibold))
                    .lineLimit(1)
                if isPinned(item) {
                    HStack(spacing: 4) {
                        Image(systemName: "pin.fill").font(.system(size: 10))
                        Text(item.subtitle).lineLimit(1)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tint)
                } else {
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 60)
        .contentShape(.rect)
    }

    @ViewBuilder
    private func listArtwork(_ item: LibraryEntry) -> some View {
        switch item.kind {
        case .playlist(let playlist): PlaylistArtwork(playlist: playlist, size: 48)
        default:
            tile(item, cornerRadius: 6, iconSize: 20, startPoint: .leading, endPoint: .trailing)
                .frame(width: 48, height: 48)
        }
    }

    private func gridCell(_ item: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { gridArtwork(item) }
                .overlay(alignment: .bottomTrailing) {
                    if case .playlist(let playlist) = item.kind {
                        ArtPlayDisc {
                            Task { await player.playPlaylist(playlist, client: account.client, toasts: toasts, downloads: downloads, profile: account.active) }
                        }
                    }
                }
            Text(item.title)
                .font(.system(size: 13, weight: .bold))
                .lineLimit(1)
                .padding(.top, 8)
            Text(item.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .contentShape(.rect)
    }

    @ViewBuilder
    private func gridArtwork(_ item: LibraryEntry) -> some View {
        switch item.kind {
        case .playlist(let playlist):
            PlaylistArtwork(playlist: playlist, size: 200, cornerRadius: 8, flexible: true)
        default:
            tile(item, cornerRadius: 8, iconSize: 30, glassDisc: true, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func tile(
        _ item: LibraryEntry,
        cornerRadius: CGFloat,
        iconSize: CGFloat,
        glassDisc: Bool = false,
        startPoint: UnitPoint,
        endPoint: UnitPoint
    ) -> some View {
        let (icon, gradient): (String, [Color]) = switch item.kind {
        case .heartedSongs: ("heart.fill", [Color(hex: 0x450AF5), Color(hex: 0x8E8EE5)])
        default: ("arrow.down.circle.fill", [Color(hex: 0x006450), Color(hex: 0x00897B)])
        }
        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(LinearGradient(colors: gradient, startPoint: startPoint, endPoint: endPoint))
            let glyph = Image(systemName: icon)
                .font(.system(size: iconSize))
                .foregroundStyle(.white)
            if glassDisc {
                glyph
                    .frame(width: 64, height: 64)
                    .appGlass(in: .circle)
            } else {
                glyph
            }
        }
    }

    private func isGreyed(_ item: LibraryEntry) -> Bool {
        LibraryEntries.isGreyed(item.kind, isOffline: account.isOffline)
    }

    private func isPinned(_ item: LibraryEntry) -> Bool {
        switch item.kind {
        case .heartedSongs, .offlineSongs: true
        case .playlist: false
        }
    }

    /// Liked Songs and Downloaded Songs are the sidebar's own items; a playlist opens on this page's stack.
    private func open(_ item: LibraryEntry) {
        switch item.kind {
        case .heartedSongs: navigation.select(.liked)
        case .offlineSongs: navigation.select(.downloaded)
        case .playlist(let playlist): openRoute(.playlist(playlist))
        }
    }
}

/// Right-click on a playlist: its menu; the pinned rows have none.
private struct PlaylistMenu: ViewModifier {
    let item: LibraryEntry

    func body(content: Content) -> some View {
        if case .playlist(let playlist) = item.kind {
            content.playlistContextMenu(playlist)
        } else {
            content
        }
    }
}
