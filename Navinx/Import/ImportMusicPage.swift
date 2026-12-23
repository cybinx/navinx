import AppCore
import ImportKit
import SwiftUI
import UniformTypeIdentifiers

/// The import's ways in (C75, D252, D254), from Settings → Servers: Apple Music on this phone, Spotify's
/// account data or playlist files, and a Spotify sign-in with the server's key or one of the person's own
/// (D258, D259). Not in the Flutter app: the owner's
/// own design, built from Settings' rows and sections.
struct ImportMusicPage: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    #if DEBUG
    @Environment(LibraryModel.self) private var savedLibrary
    #endif

    /// The Missing Music list, for its row (C75 part A).
    @State private var missing = MissingMusicModel()
    @State private var flowItem: ImportFlowItem?
    @State private var isPicking = false
    @State private var isReading = false
    @State private var failure: ImportFileReader.Failure?
    /// The server's Spotify key, asked each time the page opens (nothing kept), and whether this phone is
    /// signed in to Spotify with it.
    @State private var spotifyKey = SpotifyKeyState.checking
    @State private var isSpotifyConnected = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // The page's own title, so it moves with the page in a push and a pop (C66).
                PageTitle("Import Music")
                    .padding(.bottom, -16)
                Text("Bring your playlists, liked songs, albums and artists from another app. They're read on this iPhone, and nothing changes on your server until you confirm.")
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                SettingsSection(title: "APPLE MUSIC") {
                    SettingsRow(title: "Apple Music", subtitle: "Your library on this iPhone", action: { openRoute(.importAppleMusic) }) {
                        SettingsGlyph("music.note", colors: gradient(0xFA243C, 0xFF6482))
                    } trailing: {
                        ImportChevron()
                    }
                    .accessibilityIdentifier("importAppleMusicRow")
                }
                VStack(alignment: .leading, spacing: 6) {
                    SettingsSection(title: "SPOTIFY") {
                        SettingsRow(title: "Spotify Data or Playlist Files", subtitle: "A ZIP, a folder, or JSON and CSV files", action: { isPicking = true }) {
                            SettingsGlyph("doc.zipper", colors: gradient(0x34C759, 0x30D158))
                        } trailing: {
                            ImportChevron()
                        }
                        .accessibilityIdentifier("importFilesRow")
                        SettingsRule()
                        spotifyRows
                    }
                    Text("Spotify emails your account data as a ZIP when you ask for it in your Spotify account's privacy settings.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, 32)
                }
                if !missing.list.isEmpty {
                    SettingsSection(title: "MISSING MUSIC") {
                        SettingsRow(title: "Missing Music", subtitle: missingSubtitle, action: { openRoute(.missingMusic) }) {
                            SettingsGlyph("questionmark.circle", colors: gradient(0xFF9500, 0xFFB340))
                        } trailing: {
                            ImportChevron()
                        }
                        .accessibilityIdentifier("importMissingRow")
                    }
                }
                #if DEBUG
                SettingsSection(title: "DEBUG") {
                    SettingsRow(title: "Made-Up Library", subtitle: "Try the import with sample music", action: {
                        flowItem = ImportFlowItem(library: ImportSamples.library(from: savedLibrary))
                    }) {
                        SettingsGlyph("hammer.fill", colors: gradient(0x8E8E93, 0xAEAEB2))
                    }
                    .accessibilityIdentifier("importSampleRow")
                }
                #endif
            }
            .padding(.bottom, 40)
        }
        .disabled(isReading)
        .overlay {
            if isReading {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large).tint(Palette.accent)
                    Text("Reading…").foregroundStyle(Palette.secondaryText)
                }
                .padding(24)
                .glassEffect(in: .rect(cornerRadius: 20))
                .accessibilityIdentifier("importReading")
            }
        }
        .background(Palette.background)
        .ownPageTitle("Import Music")
        .fileImporter(
            isPresented: $isPicking,
            allowedContentTypes: [.zip, .folder, .json, .commaSeparatedText, .tabSeparatedText],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty { read(urls) }
        }
        .neutralAlert(
            LocalizedStringKey(failure.map(Self.failureTitle) ?? ""),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.map(Self.failureMessage) ?? "")
        }
        .onAppear {
            missing.load(account: account.active?.accountKey.mark)
            refreshSpotifyConnection()
        }
        .task { if spotifyKey == .checking { await checkSpotifyKey() } }
        .importFlow($flowItem)
        .onChange(of: flowItem == nil) { _, closed in
            if closed { missing.load(account: account.active?.accountKey.mark) }
        }
    }

    /// The SPOTIFY section's sign-in rows (D259): the server's key when it has one (and only that), else a
    /// key of the person's own; a question the server didn't answer can be asked again.
    @ViewBuilder
    private var spotifyRows: some View {
        switch spotifyKey {
        case .checking:
            SettingsRow(title: "Spotify") {
                spotifyGlyph
            } trailing: {
                ProgressView()
            }
            .accessibilityIdentifier("importSpotifyRow")
        case .server(let clientID):
            SettingsRow(
                title: "Spotify", subtitle: isSpotifyConnected ? "Connected" : "Sign in to read your library",
                action: { openRoute(.importSpotify(.read(clientID: clientID, isServerKey: true))) }
            ) {
                spotifyGlyph
            } trailing: {
                ImportChevron()
            }
            .accessibilityIdentifier("importSpotifyRow")
            if isSpotifyConnected {
                SettingsRule()
                SettingsRow(title: "Disconnect Spotify", titleColor: Color(hex: 0xFF3B30), action: disconnectSpotify) {
                    SettingsGlyph("xmark", colors: gradient(0xFF3B30, 0xFF453A))
                }
                .accessibilityIdentifier("importSpotifyDisconnect")
            }
        case .none:
            SettingsRow(
                title: "Use Your Own Spotify Key", subtitle: "For Spotify developers: sign in with an app of your own",
                action: { openRoute(.importSpotify(.ownKey)) }
            ) {
                SettingsGlyph("key.fill", colors: gradient(0x8E8E93, 0xAEAEB2))
            } trailing: {
                ImportChevron()
            }
            .accessibilityIdentifier("importOwnKeyRow")
        case .unchecked:
            SettingsRow(title: "Couldn't check for a Spotify key", subtitle: "Try Again", action: {
                spotifyKey = .checking
                Task { await checkSpotifyKey() }
            }) {
                spotifyGlyph
            }
            .accessibilityIdentifier("importSpotifyRetry")
        }
    }

    private var spotifyGlyph: some View {
        SettingsGlyph("music.note.list", colors: gradient(0x1DB954, 0x1ED760))
    }

    private func checkSpotifyKey() async {
        let answer = await SpotifyKeyCheck.ask(client: account.client, profile: account.active?.id)
        guard !Task.isCancelled else { return }
        spotifyKey = answer
        refreshSpotifyConnection()
        #if DEBUG
        if case .server(let clientID) = answer, SpotifyKeyCheck.standInFailure != nil {
            openRoute(.importSpotify(.read(clientID: clientID, isServerKey: true)))
        }
        #endif
    }

    private func refreshSpotifyConnection() {
        guard case .server(let clientID) = spotifyKey else {
            isSpotifyConnected = false
            return
        }
        #if DEBUG
        if SpotifyKeyCheck.standInName == "connected" {
            isSpotifyConnected = true
            return
        }
        #endif
        isSpotifyConnected = account.active.map { SpotifyLinkStore().isConnected($0, clientID: clientID) } ?? false
    }

    /// Ends this phone's Spotify sign-in for this server. Spotify's own list of connected apps isn't touched.
    private func disconnectSpotify() {
        if let profile = account.active { SpotifyLinkStore().remove(profile.id) }
        isSpotifyConnected = false
    }

    /// Reads off the main thread, then shows what was found or why nothing was.
    private func read(_ urls: [URL]) {
        isReading = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try ImportFileReader.read(urls) }
            }.value
            isReading = false
            switch outcome {
            case .success(let library):
                openRoute(.importResult(library))
            case .failure(let error):
                failure = error as? ImportFileReader.Failure ?? .unreadable
            }
        }
    }

    static func failureTitle(_ failure: ImportFileReader.Failure) -> String {
        switch failure {
        case .nothingFound: "Nothing to Import"
        case .damagedArchive, .unsupportedArchive: "Couldn't Open the ZIP"
        case .tooLarge: "Too Large to Read"
        case .unreadable: "Couldn't Read the Files"
        }
    }

    static func failureMessage(_ failure: ImportFileReader.Failure) -> String {
        switch failure {
        case .nothingFound:
            "No playlists, songs, albums or artists were found in what you picked."
        case .damagedArchive:
            "It may be damaged or not fully downloaded. Download it again, or open it in Files and pick the folder it makes."
        case .unsupportedArchive:
            "It's packed in a way Navinx can't read. Open it in Files and pick the folder it makes."
        case .tooLarge:
            "What you picked is more than Navinx reads at once. Pick Spotify's ZIP by itself, or only the playlist files."
        case .unreadable:
            "Navinx couldn't open what you picked. Try picking it again."
        }
    }
}

extension ImportMusicPage {
    private var missingSubtitle: String { Self.missingSubtitle(missing.list) }

    /// "68 songs and 2 albums not on your server yet" (here and in Settings → Servers).
    static func missingSubtitle(_ list: MissingList) -> String {
        let counts = MissingRows.counts(list)
        var things: [String] = []
        if counts.songs > 0 { things.append(SettingsFormat.songs(counts.songs).lowercased()) }
        if counts.albums > 0 { things.append(SettingsFormat.count(counts.albums, "album")) }
        if counts.artists > 0 { things.append(SettingsFormat.count(counts.artists, "artist")) }
        return things.isEmpty ? "Found, waiting to be written" : "\(ImportWords.join(things)) not on your server yet"
    }
}

/// A Settings row's chevron, as Storage's.
struct ImportChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Palette.secondaryText)
    }
}
