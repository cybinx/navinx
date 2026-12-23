import AppCore
import ImportKit
import SubsonicKit
import SwiftUI

/// "Choose from Server…" (C116): the server's search, started with a remembered song's title and first
/// artist; a tap on a song picks it to stand in the grey row's place.
struct ServerSongPicker: View {
    let entry: MissingEntry
    /// The section's title over the remembered song: where it is missing from.
    var missingFrom = "Missing from the playlist"
    let onPick: (Song) -> Void

    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var songs: [Song] = []
    @State private var isSearching = false
    @State private var failed = false

    init(entry: MissingEntry, missingFrom: String = "Missing from the playlist", onPick: @escaping (Song) -> Void) {
        self.entry = entry
        self.missingFrom = missingFrom
        self.onPick = onPick
        _query = State(initialValue: ImportNames.searchPrompt(title: entry.title, artist: entry.artist))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).font(.system(size: 15, weight: .medium)).lineLimit(2)
                        Text([entry.artist, entry.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                } header: {
                    Text(missingFrom)
                }
                Section {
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
                            .accessibilityIdentifier("chooseFromServerSong")
                        }
                    }
                } header: {
                    Text("On your server")
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search your server")
            .autocorrectionDisabled()
            .navigationTitle("Choose from Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
            .task(id: query) { await search() }
        }
        .accessibilityIdentifier("chooseFromServer")
    }

    private func search() async {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 2, let client = account.client else {
            songs = []
            failed = account.client == nil
            return
        }
        // Typing settles first.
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

/// A server song in the picker and the review: its cover, title, artist and album, and its length.
private struct ServerSongLine: View {
    let song: Song

    var body: some View {
        HStack(spacing: 12) {
            AlbumArtwork(coverArt: song.coverArt, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.system(size: 15)).lineLimit(1)
                Text([song.artist ?? "", song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(song.formattedDuration)
                .font(.system(size: 13).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Check Again's close matches on a playlist's page (C116), for a quick review: each confirmed with Add,
/// or replaced by a song chosen on the server. What is left when it closes stays missing.
struct MissingReviewSheet: View {
    @Binding var arrivals: [Arrival]
    let onAdd: (Arrival) -> Void
    let onPick: (Song, MissingEntry) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var choosingFor: MissingEntry?

    var body: some View {
        NavigationStack {
            List {
                ForEach(arrivals) { arrival in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(arrival.entry.title).font(.system(size: 15, weight: .medium)).lineLimit(2)
                            if !arrival.entry.artist.isEmpty {
                                Text(arrival.entry.artist).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Text("On your server: " + [arrival.foundTitle, arrival.foundAlbum].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 10) {
                            Button("Add") {
                                take(arrival)
                                onAdd(arrival)
                            }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("reviewAdd")
                            Button("Choose from Server\u{2026}") { choosingFor = arrival.entry }
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("reviewChoose")
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Review Matches")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $choosingFor) { entry in
                ServerSongPicker(entry: entry) { song in
                    if let arrival = arrivals.first(where: { $0.entry.id == entry.id }) { take(arrival) }
                    onPick(song, entry)
                }
            }
        }
        .accessibilityIdentifier("missingReview")
    }

    /// Off the review; the sheet closes with the last one.
    private func take(_ arrival: Arrival) {
        arrivals.removeAll { $0.id == arrival.id }
        if arrivals.isEmpty { dismiss() }
    }
}
