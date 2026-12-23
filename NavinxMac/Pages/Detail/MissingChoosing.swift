import AppCore
import ImportKit
import SubsonicKit
import SwiftUI

/// "Choose from Server…" (C116, the iPhone's `ServerSongPicker`): the server's search, started with the
/// missing song's title and first artist; a click on a song picks it for the grey row's place.
struct ServerSongPicker: View {
    let entry: MissingEntry
    let onPick: (Song) -> Void

    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var songs: [Song] = []
    @State private var isSearching = false
    @State private var failed = false

    init(entry: MissingEntry, onPick: @escaping (Song) -> Void) {
        self.entry = entry
        self.onPick = onPick
        _query = State(initialValue: ImportNames.searchPrompt(title: entry.title, artist: entry.artist))
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Choose from Server")
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 16)
            TextField("Search your server", text: $query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .padding(16)
            List {
                Section("Missing from the playlist") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                        Text([entry.artist, entry.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                Section("On your server") {
                    if isSearching && songs.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if failed {
                        Text("Couldn't be checked with your server.").foregroundStyle(.secondary)
                    } else if songs.isEmpty {
                        Text("No songs found.").foregroundStyle(.secondary)
                    } else {
                        ForEach(songs) { song in
                            Button {
                                onPick(song)
                                dismiss()
                            } label: {
                                ServerSongLine(song: song)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .listStyle(.inset)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 520)
        .task(id: query) { await search() }
    }

    private func search() async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2, let client = account.client else {
            songs = []
            failed = account.client == nil
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            let result = try await client.search(words, artistCount: 0, albumCount: 0, songCount: 40)
            guard !Task.isCancelled else { return }
            songs = result.songs
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            songs = []
            failed = true
        }
    }
}

private struct ServerSongLine: View {
    let song: Song

    var body: some View {
        HStack(spacing: 10) {
            AlbumArtwork(coverArt: song.coverArt, size: 36, cornerRadius: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.system(size: 13)).lineLimit(1)
                Text([song.artist ?? "", song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(song.formattedDuration)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Check Again's close matches (C116, the iPhone's `MissingReviewSheet`): each confirmed with Add, or replaced
/// by a song chosen on the server; what's left when it closes stays missing.
struct MissingReviewSheet: View {
    @Binding var arrivals: [Arrival]
    let onAdd: (Arrival) -> Void
    let onPick: (Song, MissingEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choosingFor: MissingEntry?

    var body: some View {
        VStack(spacing: 0) {
            Text("Review Matches")
                .font(.system(size: 15, weight: .semibold))
                .padding(.top, 16)
            List {
                ForEach(arrivals) { arrival in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(arrival.entry.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                            if !arrival.entry.artist.isEmpty {
                                Text(arrival.entry.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Text("On your server: " + [arrival.foundTitle, arrival.foundAlbum].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button("Add") {
                                take(arrival)
                                onAdd(arrival)
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Choose from Server\u{2026}") { choosingFor = arrival.entry }
                                .buttonStyle(.bordered)
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.inset)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 460, height: 480)
        .sheet(item: $choosingFor) { entry in
            ServerSongPicker(entry: entry) { song in
                if let arrival = arrivals.first(where: { $0.entry.id == entry.id }) { take(arrival) }
                onPick(song, entry)
            }
        }
    }

    private func take(_ arrival: Arrival) {
        arrivals.removeAll { $0.id == arrival.id }
        if arrivals.isEmpty { dismiss() }
    }
}

/// A playlist's song that isn't on the server yet (C79): greyed, text only. A double-click or Return checks the
/// server for it; the right-click menu has Choose from Server…, the server's section and Forget.
struct MissingSongRow: View {
    let entry: MissingEntry
    let isChecking: Bool

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(light: 0xE0E0E0, dark: 0x2A2A2A))
                .frame(width: 36, height: 36)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            Text(entry.title)
                .font(.system(size: 13))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.artist)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(entry.album ?? "")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if isChecking { ProgressView().controlSize(.small) }
            }
            .frame(width: 44 + 12 + 22, alignment: .trailing)
        }
        .frame(height: 44)
        .opacity(0.4)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.title, entry.artist, "not on your server"].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityHint("Checks your server")
    }
}
