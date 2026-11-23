import ImportKit
import SwiftUI

/// What a reading found (C75, part B): the counts of each kind and the playlists' names, then Continue
/// into the flow (choose, match, the Missing step, the writes; part A), in a sheet. Done there brings
/// the user back to the import's page. Not in the Flutter app.
struct ImportResultPage: View {
    let library: ImportedLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var flowItem: ImportFlowItem?

    /// The playlists shown by name: all but Apple Music's library songs, which are a kind of their own.
    private var shownPlaylists: [ImportedPlaylist] {
        library.playlists.filter { $0.role != .librarySongs }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // The page's own title, so it moves with the page in a push and a pop (C66).
                PageTitle(Self.title(library.source))
                    .padding(.bottom, -16)
                SettingsSection(title: "FOUND") {
                    let kinds = Self.kinds(library)
                    ForEach(kinds, id: \.title) { kind in
                        SettingsRow(title: kind.title, subtitle: kind.subtitle) {
                            SettingsGlyph(kind.systemImage, colors: gradient(0x5856D6, 0x7B68EE))
                        } trailing: {
                            Text("\(kind.count)").monospacedDigit().fixedSize()
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("importCount-\(kind.title)")
                        if kind.title != kinds.last?.title { SettingsRule() }
                    }
                }
                if !shownPlaylists.isEmpty {
                    SettingsSection(title: "PLAYLISTS") {
                        ForEach(Array(shownPlaylists.enumerated()), id: \.element.id) { index, playlist in
                            SettingsRow(title: playlist.name, subtitle: Self.playlistSubtitle(playlist)) {
                                EmptyView()
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("importPlaylist")
                            if index < shownPlaylists.count - 1 { SettingsRule(indent: 16) }
                        }
                    }
                }
                if !library.unreadPlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsSection(title: "NOT READ") {
                            ForEach(Array(library.unreadPlaylists.enumerated()), id: \.offset) { index, name in
                                SettingsRow(title: name) {
                                    EmptyView()
                                }
                                .accessibilityIdentifier("importUnreadPlaylist")
                                if index < library.unreadPlaylists.count - 1 { SettingsRule(indent: 16) }
                            }
                        }
                        Text(Self.followedNote)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.horizontal, 32)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    if library.playlistsFailed > 0 {
                        Text(Self.failedNote(library.playlistsFailed))
                    }
                    if library.unreadItems > 0 {
                        Text(Self.unreadNote(library.unreadItems))
                    }
                    Text("Nothing has been sent anywhere or changed on your server.")
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, -12)
            }
            .padding(.bottom, 40)
        }
        .safeAreaInset(edge: .bottom) {
            ImportBottomBar(title: "Continue", isEnabled: !library.isEmpty, note: nil, identifier: "importContinue") {
                flowItem = ImportFlowItem(library: library, onFinished: { dismiss() })
            }
        }
        .background(Palette.background)
        .ownPageTitle(Self.title(library.source))
        .importFlow($flowItem)
    }

    /// "12 songs", or "12 songs, as liked songs" for a playlist that goes to favourites.
    static func playlistSubtitle(_ playlist: ImportedPlaylist) -> String {
        let songs = CountText.songs(playlist.songs.count)
        return playlist.role == .favourites ? "\(songs), as liked songs" : songs
    }

    /// Why the playlists under "NOT READ" weren't read (the owner's words, D259).
    static let followedNote = "Spotify doesn't let apps read playlists you follow but didn't make. Use Spotify Data or Playlist Files for these."

    /// The person's own playlists Spotify refused or failed to give.
    static func failedNote(_ count: Int) -> String {
        count == 1
            ? "1 of your playlists couldn't be read. Try again later."
            : "\(count) of your playlists couldn't be read. Try again later."
    }

    /// Why some entries aren't in the counts: they weren't songs, or had no title.
    static func unreadNote(_ count: Int) -> String {
        count == 1
            ? "1 item wasn't read as a song: a podcast episode, an audiobook, or a row with no title."
            : "\(count) items weren't read as songs: podcast episodes, audiobooks, or rows with no title."
    }

    static func title(_ source: ImportSource) -> String {
        switch source {
        case .appleMusic: "From Apple Music"
        case .spotifyDataDownload, .spotifyAccount: "From Spotify"
        case .playlistFile: "From Your Files"
        }
    }

    struct Kind {
        let title: String
        let subtitle: String?
        let systemImage: String
        let count: Int
    }

    /// The kinds that hold anything, in the plan's order.
    /// Playlists are those made as playlists; liked songs include the playlists that go to favourites;
    /// Apple Music's other library songs are counted on their own.
    static func kinds(_ library: ImportedLibrary) -> [Kind] {
        let playlists = library.playlists.filter { $0.role == .playlist }
        let librarySongs = library.playlists.filter { $0.role == .librarySongs }.reduce(0) { $0 + $1.songs.count }
        return [
            Kind(title: "Playlists", subtitle: playlists.isEmpty ? nil : CountText.songs(playlists.reduce(0) { $0 + $1.songs.count }),
                 systemImage: "music.note.list", count: playlists.count),
            Kind(title: "Liked Songs", subtitle: nil, systemImage: "heart.fill", count: library.likedSongCountAtStart),
            Kind(title: "Albums", subtitle: nil, systemImage: "square.stack.fill", count: library.albums.count),
            Kind(title: "Artists", subtitle: nil, systemImage: "music.microphone", count: library.artists.count),
            Kind(title: "Library Songs", subtitle: "Other songs in your library", systemImage: "music.note", count: librarySongs),
        ].filter { $0.count > 0 }
    }
}
