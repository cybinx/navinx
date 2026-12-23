import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// Downloaded Songs (the iPhone's `DownloadsView`, "Downloads"): every downloaded song and every album with one,
/// following the downloads as they land. Its toolbar opens Playlist Downloads (on the iPhone in Settings ›
/// Storage, the Mac's M6).
struct DownloadsPage: View {
    private enum Segment: Hashable { case songs, albums }

    @Environment(DownloadModel.self) private var downloads
    @Environment(\.openLibraryRoute) private var openRoute
    @State private var segment: Segment = .songs
    @State private var selection: Set<SongListID> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                PageHeading("Downloads")
                Picker("Downloads", selection: $segment) {
                    Text("Songs").tag(Segment.songs)
                    Text("Albums").tag(Segment.albums)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.trailing, 24)
            }
            if segment == .songs {
                songsPage
            } else {
                albumsPage
            }
        }
        .pageBackground()
        .navigationTitle("Downloads")
        .onAppear { pageNote("downloads songs=\(downloads.offlineSongs.count) albums=\(downloads.downloadedAlbums.count)") }
        .toolbar {
            ToolbarItem {
                Button("Playlist Downloads", systemImage: "music.note.list") { openRoute(.playlistDownloads) }
                    .help("Playlist Downloads")
            }
        }
    }

    @ViewBuilder
    private var songsPage: some View {
        let songs = downloads.offlineSongs
        if songs.isEmpty {
            EmptyMessage(icon: "checkmark.circle", text: "No downloaded songs yet")
        } else {
            List(selection: $selection) {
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
        }
    }

    @ViewBuilder
    private var albumsPage: some View {
        let albums = downloads.downloadedAlbums
        if albums.isEmpty {
            EmptyMessage(icon: "opticaldisc", text: "No downloaded albums yet")
        } else {
            ScrollView { AlbumGrid(albums: albums) }
        }
    }
}

/// Playlist Downloads (the iPhone's `PlaylistDownloadsView`): each playlist with how many of its songs are
/// downloaded, its songs asked of the server six at a time.
struct PlaylistDownloadsPage: View {
    @Environment(LibraryModel.self) private var library
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(\.openLibraryRoute) private var openRoute
    @State private var songs: [String: [Song]] = [:]

    private var playlists: [Playlist] {
        library.playlists.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    var body: some View {
        // A stack, not a Group: a Group gives its modifiers to each child, so the load ran again when the page came.
        ZStack {
            if playlists.isEmpty {
                Text("No playlists found")
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(playlists) { playlist in
                    row(playlist)
                        .contentShape(.rect)
                        .onTapGesture(count: 2) { openRoute(.playlist(playlist)) }
                        .playlistContextMenu(playlist)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .pageBackground()
        .navigationTitle("Playlist Downloads")
        .task(id: playlists.map(\.id)) { await load() }
    }

    private func load() async {
        for playlist in playlists {
            if let saved = downloads.playlist(id: playlist.id)?.songs ?? library.openedPlaylists[playlist.id]?.songs {
                songs[playlist.id] = saved
            }
        }
        guard let client = account.client else { return }
        let ids = playlists.map(\.id)
        for start in stride(from: 0, to: ids.count, by: 6) {
            let batch = ids[start..<min(start + 6, ids.count)]
            let found = await withTaskGroup(of: (String, [Song]?).self) { group in
                for id in batch {
                    group.addTask { (id, try? await client.playlist(id: id).songs ?? []) }
                }
                var found: [(String, [Song]?)] = []
                for await result in group { found.append(result) }
                return found
            }
            guard !Task.isCancelled else { return }
            for case let (id, list?) in found { songs[id] = list }
        }
    }

    private func row(_ playlist: Playlist) -> some View {
        HStack(spacing: 12) {
            Group {
                if playlist.coverArt != nil {
                    AlbumArtwork(coverArt: playlist.coverArt, size: 40, cornerRadius: 6)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Palette.accent.opacity(0.15))
                        .frame(width: 40, height: 40)
                        .overlay { Image(systemName: "music.note").foregroundStyle(.tint) }
                }
            }
            Text(playlist.name)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            status(playlist)
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func status(_ playlist: Playlist) -> some View {
        if let list = songs[playlist.id] {
            let total = list.count
            let done = downloads.downloadedCount(list)
            if total > 0, done >= total {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 14))
                    Text("\(done) / \(total)").font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Palette.green)
            } else {
                Text("\(done) / \(total)")
                    .font(.system(size: 13))
                    .foregroundStyle(done > 0 ? AnyShapeStyle(Palette.orange) : AnyShapeStyle(.primary.opacity(0.5)))
            }
        } else {
            Text(PlaylistMembership.countText(playlist.songCount))
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.5))
        }
    }
}
